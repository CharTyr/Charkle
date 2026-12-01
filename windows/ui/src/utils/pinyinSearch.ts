import { PINYIN_ALT_BY_SYLLABLE, PINYIN_PRIMARY_BY_SYLLABLE } from './pinyinData';

let cachedCharReadings: Map<string, readonly string[]> | null = null;

function getCharReadingsMap(): Map<string, readonly string[]> {
  if (cachedCharReadings) return cachedCharReadings;
  const map = new Map<string, string[]>();

  for (const [syllable, chars] of Object.entries(PINYIN_PRIMARY_BY_SYLLABLE)) {
    for (const ch of chars) {
      const existing = map.get(ch);
      if (existing) {
        if (!existing.includes(syllable)) existing.push(syllable);
      } else {
        map.set(ch, [syllable]);
      }
    }
  }

  for (const [syllable, chars] of Object.entries(PINYIN_ALT_BY_SYLLABLE)) {
    for (const ch of chars) {
      const existing = map.get(ch);
      if (existing) {
        if (!existing.includes(syllable)) existing.push(syllable);
      } else {
        map.set(ch, [syllable]);
      }
    }
  }

  cachedCharReadings = map;
  return map;
}

export function isHanChar(ch: string): boolean {
  const cp = ch.codePointAt(0);
  if (cp === undefined) return false;
  return (cp >= 0x3400 && cp <= 0x9fff) || (cp >= 0x20000 && cp <= 0x323af);
}

export function containsHan(text: string): boolean {
  for (const ch of text) {
    if (isHanChar(ch)) return true;
  }
  return false;
}

/**
 * Case-insensitive, diacritic-insensitive, full-width-ASCII-insensitive, whitespace-trimmed
 * normalization matching `Sources/CharkleCore/Database/SearchText.swift` and
 * `windows/crates/charkle-types/src/search_text.rs`.
 */
export function normalizeSearchText(text: string): string {
  const trimmed = text.trim();
  if (!trimmed) return '';
  let mapped = '';
  for (const ch of trimmed) {
    const cp = ch.codePointAt(0)!;
    if (cp === 0x3000) {
      mapped += ' ';
    } else if (cp >= 0xff01 && cp <= 0xff5e) {
      mapped += String.fromCodePoint(cp - 0xfee0);
    } else {
      mapped += ch;
    }
  }
  // NFD decompose & strip combining diacritical marks (0300..036F), then lowercase & collapse edges.
  return mapped
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .trim();
}

export function getHanPinyinReadings(ch: string): readonly string[] {
  return getCharReadingsMap().get(ch) ?? [];
}

interface PinyinEntry {
  full: string;
  initials: string;
}

const PINYIN_CACHE_LIMIT = 1500;
const pinyinCache = new Map<string, PinyinEntry>();

interface SequenceAtom {
  kind: 'han' | 'alnum';
  readings: readonly string[];
  initialReadings: readonly string[];
}

function buildAtoms(text: string): SequenceAtom[] {
  const map = getCharReadingsMap();
  const atoms: SequenceAtom[] = [];
  let alnumBuf = '';

  const flushAlnum = () => {
    if (!alnumBuf) return;
    const norm = normalizeSearchText(alnumBuf);
    if (norm) {
      atoms.push({
        kind: 'alnum',
        readings: [norm],
        initialReadings: [norm[0]!, norm],
      });
    }
    alnumBuf = '';
  };

  for (const ch of text) {
    if (isHanChar(ch)) {
      flushAlnum();
      const readings = map.get(ch);
      if (readings && readings.length > 0) {
        const initials: string[] = [];
        for (const r of readings) {
          const first = r[0];
          if (first && !initials.includes(first)) initials.push(first);
        }
        atoms.push({
          kind: 'han',
          readings,
          initialReadings: initials,
        });
      }
    } else {
      const cp = ch.codePointAt(0)!;
      const folded =
        cp >= 0xff01 && cp <= 0xff5e ? String.fromCodePoint(cp - 0xfee0) : ch;
      if (/[a-zA-Z0-9]/.test(folded)) {
        alnumBuf += folded.toLowerCase();
      } else {
        flushAlnum();
      }
    }
  }
  flushAlnum();
  return atoms;
}

/**
 * Extracts `(full, initials)` pinyin representations across Han and mixed Chinese/English
 * strings, including space-separated, syllable-aligned suffixes, and polyphone combinations.
 */
export function extractPinyin(text: string): PinyinEntry {
  if (!text || !containsHan(text)) {
    return { full: '', initials: '' };
  }
  const cached = pinyinCache.get(text);
  if (cached) return cached;

  const atoms = buildAtoms(text);
  const fullParts: string[] = [];
  const initialParts: string[] = [];
  const seenFull = new Set<string>();
  const seenInitials = new Set<string>();

  const pushFull = (val: string) => {
    if (val && !seenFull.has(val)) {
      seenFull.add(val);
      fullParts.push(val);
    }
  };
  const pushInitial = (val: string) => {
    if (val && !seenInitials.has(val)) {
      seenInitials.add(val);
      initialParts.push(val);
    }
  };

  // Build bounded polyphone reading combinations (up to 16 variants for tags/phrases).
  const MAX_VARIANTS = 16;
  let fullCombos: string[][] = [[]];
  let initCombos: string[][] = [[]];

  for (const atom of atoms.slice(0, 24)) {
    const nextFull: string[][] = [];
    for (const combo of fullCombos) {
      const branchLimit = fullCombos.length >= MAX_VARIANTS ? 1 : atom.readings.length;
      for (let i = 0; i < branchLimit && nextFull.length < MAX_VARIANTS; i++) {
        nextFull.push([...combo, atom.readings[i]!]);
      }
    }
    fullCombos = nextFull;

    const nextInit: string[][] = [];
    for (const combo of initCombos) {
      const branchLimit = initCombos.length >= MAX_VARIANTS ? 1 : atom.initialReadings.length;
      for (let i = 0; i < branchLimit && nextInit.length < MAX_VARIANTS; i++) {
        nextInit.push([...combo, atom.initialReadings[i]!]);
      }
    }
    initCombos = nextInit;
  }

  for (const syllables of fullCombos) {
    if (syllables.length === 0) continue;
    pushFull(syllables.join(' '));
    for (let start = 0; start < Math.min(syllables.length, 16); start++) {
      pushFull(syllables.slice(start).join(''));
    }
  }

  for (const inits of initCombos) {
    if (inits.length === 0) continue;
    for (let start = 0; start < Math.min(inits.length, 16); start++) {
      pushInitial(inits.slice(start).join(''));
    }
  }

  const entry: PinyinEntry = {
    full: fullParts.join(' '),
    initials: initialParts.join(' '),
  };

  if (pinyinCache.size >= PINYIN_CACHE_LIMIT) {
    const firstKey = pinyinCache.keys().next().value;
    if (firstKey !== undefined) pinyinCache.delete(firstKey);
  }
  pinyinCache.set(text, entry);
  return entry;
}

/**
 * Computes fuzzy ranking score matching `SearchText.fuzzyScore` (macOS & Rust):
 * - 1.00: exact normalized match
 * - 0.90: normalized prefix match
 * - 0.80: normalized substring match
 * - 0.75: full Mandarin pinyin match (including polyphones & mixed CN/EN)
 * - 0.65: pinyin initials match (e.g. `jz` -> `建筑`, `uisj` -> `UI设计`)
 */
export function fuzzyMatchScore(query: string, candidate: string): number | null {
  const needle = normalizeSearchText(query);
  if (!needle) return 0.4;
  const text = normalizeSearchText(candidate);
  if (!text) return null;

  if (text === needle) return 1.0;
  if (text.startsWith(needle)) return 0.9;
  if (text.includes(needle)) return 0.8;

  if (containsHan(candidate)) {
    const { full, initials } = extractPinyin(candidate);
    const compactNeedle = needle.replace(/\s+/g, '');
    if (full && (full.includes(needle) || (compactNeedle && full.includes(compactNeedle)))) {
      return 0.75;
    }
    if (initials && compactNeedle && initials.includes(compactNeedle)) {
      return 0.65;
    }
  }

  return null;
}

/**
 * Returns the first matching UTF-16 character span `{ start, end }` in `candidate` for UI
 * highlight emphasis — supporting both direct text matches (case/width/diacritic-insensitive)
 * and Pinyin / initials matches on Han characters (e.g. `jz` highlights `建筑` in `极简建筑`).
 */
export function findTagMatchHighlight(
  candidate: string,
  rawToken: string,
): { start: number; end: number } | null {
  const needle = normalizeSearchText(rawToken);
  if (!needle || !candidate) return null;

  // Build normalized char-to-original-index map for accurate direct substring highlighting.
  const chars = Array.from(candidate);
  const normChars: string[] = [];
  const origOffsets: number[] = [];
  let offset = 0;
  for (const ch of chars) {
    const norm = normalizeSearchText(ch);
    const len = ch.length;
    if (norm.length > 0) {
      for (const nc of norm) {
        normChars.push(nc);
        origOffsets.push(offset);
      }
    } else if (/\s/.test(ch)) {
      normChars.push(' ');
      origOffsets.push(offset);
    }
    offset += len;
  }

  const normStr = normChars.join('');
  const directIdx = normStr.indexOf(needle);
  if (directIdx !== -1) {
    const start = origOffsets[directIdx] ?? 0;
    const endIdx = directIdx + needle.length - 1;
    const lastStart = origOffsets[endIdx] ?? start;
    // Advance past the full code point at lastStart
    const cp = candidate.codePointAt(lastStart);
    const end = lastStart + (cp !== undefined && cp > 0xffff ? 2 : 1);
    return { start, end };
  }

  // Fallback: highlight contiguous Han/Latin segment matched by pinyin or initials.
  const compactNeedle = needle.replace(/\s+/g, '');
  if (!compactNeedle || !/^[a-z0-9]+$/.test(compactNeedle) || !containsHan(candidate)) {
    return null;
  }

  const map = getCharReadingsMap();
  const tokenSlices: Array<{ start: number; end: number; readings: readonly string[] }> = [];
  let cursor = 0;
  for (const ch of chars) {
    const end = cursor + ch.length;
    if (isHanChar(ch)) {
      const r = map.get(ch);
      tokenSlices.push({ start: cursor, end, readings: r && r.length > 0 ? r : [] });
    } else {
      const n = normalizeSearchText(ch);
      tokenSlices.push({ start: cursor, end, readings: n ? [n] : [] });
    }
    cursor = end;
  }

  // Pass 1: try syllable-by-syllable full pinyin prefix match starting at each position
  for (let i = 0; i < tokenSlices.length; i++) {
    const matchEnd = matchPinyinFullFrom(tokenSlices, i, compactNeedle, 0);
    if (matchEnd !== null) {
      return { start: tokenSlices[i]!.start, end: tokenSlices[matchEnd]!.end };
    }
  }

  // Pass 2: try initials match starting at each position
  for (let i = 0; i < tokenSlices.length; i++) {
    if (i + compactNeedle.length > tokenSlices.length) break;
    let ok = true;
    for (let k = 0; k < compactNeedle.length; k++) {
      const targetCh = compactNeedle[k]!;
      const readings = tokenSlices[i + k]!.readings;
      if (!readings.some((r) => r.startsWith(targetCh))) {
        ok = false;
        break;
      }
    }
    if (ok) {
      return {
        start: tokenSlices[i]!.start,
        end: tokenSlices[i + compactNeedle.length - 1]!.end,
      };
    }
  }

  return null;
}

function matchPinyinFullFrom(
  slices: Array<{ start: number; end: number; readings: readonly string[] }>,
  sliceIdx: number,
  needle: string,
  needlePos: number,
): number | null {
  if (sliceIdx >= slices.length) return null;
  const remaining = needle.slice(needlePos);
  if (!remaining) return sliceIdx - 1;
  const readings = slices[sliceIdx]!.readings;
  if (readings.length === 0) return null;

  for (const reading of readings) {
    if (!reading) continue;
    if (reading.startsWith(remaining)) {
      return sliceIdx;
    }
    if (remaining.startsWith(reading)) {
      const next = matchPinyinFullFrom(slices, sliceIdx + 1, needle, needlePos + reading.length);
      if (next !== null) return next;
    }
  }
  return null;
}
