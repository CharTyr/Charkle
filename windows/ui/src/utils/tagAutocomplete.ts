import type { AssetRecord, TagCount } from '../types/domain';
import { fuzzyMatchScore, normalizeSearchText } from './pinyinSearch';

export type TagAutocompleteOptionKind = 'existing' | 'createNew';

export interface TagAutocompleteOption {
  id: string;
  name: string;
  kind: TagAutocompleteOptionKind;
  count: number;
  isAISuggested: boolean;
  matchScore: number;
}

export interface TagAutocompleteParsedInput {
  committedPrefixTags: string[];
  activeToken: string;
  hasTrailingSeparator: boolean;
}

export interface TagAutocompleteResult {
  activeToken: string;
  committedPrefixTags: string[];
  alreadyAppliedExactMatch: string | null;
  options: TagAutocompleteOption[];
  isEmptyQuery: boolean;
}

export interface SuggestTagsParams {
  input: string;
  libraryTags: readonly TagCount[];
  recentTagNames?: readonly string[];
  tagUsageFrequency?: Readonly<Record<string, number>>;
  suggestedAssetTags?: readonly string[];
  excludedTags?: readonly string[];
  allowCreateNew?: boolean;
  limit?: number;
  emptyQueryLimit?: number;
}

const SEPARATOR_REGEX = /[,，]/;
const EDGE_TRIM_REGEX = /^[\s#＃]+|[\s#＃]+$/g;

/** Cleans a single raw tag token by stripping leading/trailing `#`/`＃` and whitespace. */
export function cleanTagToken(raw: string): string {
  return raw.replace(EDGE_TRIM_REGEX, '');
}

/**
 * Parses comma-separated manual tag input (e.g. `"光影, #jz"`) into already-completed prefix tags
 * and the active trailing token currently being typed.
 */
export function parseTagDraftInput(rawInput: string): TagAutocompleteParsedInput {
  const segments = rawInput.split(SEPARATOR_REGEX);
  if (segments.length <= 1) {
    return {
      committedPrefixTags: [],
      activeToken: cleanTagToken(rawInput),
      hasTrailingSeparator: false,
    };
  }

  const seen = new Set<string>();
  const committed: string[] = [];
  for (let i = 0; i < segments.length - 1; i++) {
    const cleaned = cleanTagToken(segments[i] ?? '');
    if (!cleaned) continue;
    const norm = normalizeSearchText(cleaned);
    if (!norm || seen.has(norm)) continue;
    seen.add(norm);
    committed.push(cleaned);
  }

  return {
    committedPrefixTags: committed,
    activeToken: cleanTagToken(segments[segments.length - 1] ?? ''),
    hasTrailingSeparator: true,
  };
}

interface Candidate {
  name: string;
  norm: string;
  count: number;
  isAISuggested: boolean;
}

/**
 * Ranks manual tag autocomplete suggestions with 1:1 parity to macOS `TagAutocomplete.suggest`:
 * - Chinese characters, English case/width/diacritic-insensitive matching
 * - Full Mandarin Pinyin & polyphone matching (e.g. `jianzhu` -> `建筑`, `chongqing` -> `重庆`)
 * - Pinyin initials matching (e.g. `jz` -> `建筑`, `uisj` -> `UI设计`)
 * - Multi-word space-separated filtering
 * - Comma / Chinese-comma multi-tag draft awareness
 * - Empty-focus recent & frequent suggestions
 * - AI-suggested / recency / library-count / brevity tie-breaking
 */
export function suggestTags(params: SuggestTagsParams): TagAutocompleteResult {
  const {
    input,
    libraryTags,
    recentTagNames = [],
    tagUsageFrequency = {},
    suggestedAssetTags = [],
    excludedTags = [],
    allowCreateNew = true,
    limit = 8,
    emptyQueryLimit = 6,
  } = params;

  const parsed = parseTagDraftInput(input);

  const excludedDisplayByNorm = new Map<string, string>();
  for (const tag of excludedTags) {
    const cleaned = cleanTagToken(tag);
    const norm = normalizeSearchText(cleaned);
    if (norm && !excludedDisplayByNorm.has(norm)) {
      excludedDisplayByNorm.set(norm, cleaned);
    }
  }
  for (const tag of parsed.committedPrefixTags) {
    const norm = normalizeSearchText(tag);
    if (norm && !excludedDisplayByNorm.has(norm)) {
      excludedDisplayByNorm.set(norm, tag);
    }
  }

  const recentRankByNorm = new Map<string, number>();
  recentTagNames.forEach((name, idx) => {
    const norm = normalizeSearchText(cleanTagToken(name));
    if (norm && !recentRankByNorm.has(norm)) {
      recentRankByNorm.set(norm, idx);
    }
  });

  const freqByNorm = new Map<string, number>();
  for (const [name, count] of Object.entries(tagUsageFrequency)) {
    if (count <= 0) continue;
    const norm = normalizeSearchText(cleanTagToken(name));
    if (!norm) continue;
    freqByNorm.set(norm, Math.max(freqByNorm.get(norm) ?? 0, count));
  }

  const suggestedSet = new Set<string>();
  const cleanedSuggestedTags: string[] = [];
  for (const raw of suggestedAssetTags) {
    const cleaned = cleanTagToken(raw);
    const norm = normalizeSearchText(cleaned);
    if (!norm || suggestedSet.has(norm)) continue;
    suggestedSet.add(norm);
    cleanedSuggestedTags.push(cleaned);
  }

  const candidatesByNorm = new Map<string, Candidate>();
  for (const tagCount of libraryTags) {
    const cleaned = cleanTagToken(tagCount.name);
    const norm = normalizeSearchText(cleaned);
    if (!norm) continue;
    const existing = candidatesByNorm.get(norm);
    if (existing) {
      if (tagCount.count > existing.count) {
        candidatesByNorm.set(norm, {
          name: cleaned,
          norm,
          count: tagCount.count,
          isAISuggested: existing.isAISuggested || suggestedSet.has(norm),
        });
      }
    } else {
      candidatesByNorm.set(norm, {
        name: cleaned,
        norm,
        count: tagCount.count,
        isAISuggested: suggestedSet.has(norm),
      });
    }
  }

  for (const suggested of cleanedSuggestedTags) {
    const norm = normalizeSearchText(suggested);
    if (!candidatesByNorm.has(norm)) {
      candidatesByNorm.set(norm, {
        name: suggested,
        norm,
        count: 0,
        isAISuggested: true,
      });
    }
  }

  const candidates = Array.from(candidatesByNorm.values()).filter(
    (c) => !excludedDisplayByNorm.has(c.norm),
  );

  // Empty active token: show recent & frequently used tags for one-click tagging.
  if (!parsed.activeToken) {
    const ranked = candidates
      .map((candidate) => {
        const rank = recentRankByNorm.get(candidate.norm);
        const recencyScore =
          rank !== undefined
            ? 200 + Math.max(0, 60 - rank) * 2 + Math.min(freqByNorm.get(candidate.norm) ?? 1, 50) * 3
            : 0;
        const libraryScore = candidate.count > 0 ? 20 + Math.log2(1 + candidate.count) * 10 : 0;
        const aiScore = candidate.isAISuggested ? 8 : 0;
        const total = recencyScore + libraryScore + aiScore;
        return { candidate, total };
      })
      .filter((item) => item.total > 0)
      .sort((a, b) => {
        if (a.total !== b.total) return b.total - a.total;
        if (a.candidate.count !== b.candidate.count) return b.candidate.count - a.candidate.count;
        return a.candidate.name.localeCompare(b.candidate.name, 'zh-CN');
      })
      .slice(0, Math.max(0, emptyQueryLimit))
      .map(
        ({ candidate, total }): TagAutocompleteOption => ({
          id: `tag:${candidate.norm}`,
          name: candidate.name,
          kind: 'existing',
          count: candidate.count,
          isAISuggested: candidate.isAISuggested,
          matchScore: total,
        }),
      );

    return {
      activeToken: '',
      committedPrefixTags: parsed.committedPrefixTags,
      alreadyAppliedExactMatch: null,
      options: ranked,
      isEmptyQuery: true,
    };
  }

  const needle = normalizeSearchText(parsed.activeToken);
  const alreadyApplied = excludedDisplayByNorm.get(needle) ?? null;
  const queryParts = needle.split(/\s+/).filter(Boolean);
  const hasMultiParts = queryParts.length >= 2;

  const matched: Array<{ candidate: Candidate; primaryScore: number; tieBreaker: number }> = [];

  for (const candidate of candidates) {
    let primaryScore = fuzzyMatchScore(needle, candidate.name);
    if (
      primaryScore === null &&
      hasMultiParts &&
      queryParts.every((part) => fuzzyMatchScore(part, candidate.name) !== null)
    ) {
      primaryScore = 0.6;
    }
    if (primaryScore === null) continue;

    const aiBonus = candidate.isAISuggested ? 25 : 0;
    const rank = recentRankByNorm.get(candidate.norm);
    const recentBonus = rank !== undefined && rank < 60 ? (60 - rank) * 0.6 : 0;
    const countBonus = Math.log2(1 + Math.max(0, candidate.count)) * 4;
    const brevityBonus = Math.max(0, 4 - candidate.name.length * 0.15);
    const tieBreaker = aiBonus + recentBonus + countBonus + brevityBonus;
    matched.push({ candidate, primaryScore, tieBreaker });
  }

  matched.sort((a, b) => {
    if (a.primaryScore !== b.primaryScore) return b.primaryScore - a.primaryScore;
    if (a.tieBreaker !== b.tieBreaker) return b.tieBreaker - a.tieBreaker;
    if (a.candidate.count !== b.candidate.count) return b.candidate.count - a.candidate.count;
    return a.candidate.name.localeCompare(b.candidate.name, 'zh-CN');
  });

  const hasExactExistingCandidate = candidatesByNorm.has(needle);
  const options: TagAutocompleteOption[] = matched.slice(0, Math.max(0, limit)).map((item) => ({
    id: `tag:${item.candidate.norm}`,
    name: item.candidate.name,
    kind: 'existing',
    count: item.candidate.count,
    isAISuggested: item.candidate.isAISuggested,
    matchScore: item.primaryScore,
  }));

  if (allowCreateNew && !alreadyApplied && !hasExactExistingCandidate && needle) {
    options.push({
      id: `create:${needle}`,
      name: parsed.activeToken,
      kind: 'createNew',
      count: 0,
      isAISuggested: false,
      matchScore: 0,
    });
  }

  return {
    activeToken: parsed.activeToken,
    committedPrefixTags: parsed.committedPrefixTags,
    alreadyAppliedExactMatch: alreadyApplied,
    options,
    isEmptyQuery: false,
  };
}

/**
 * Resolves the final deduplicated list of tags to commit when selecting `option` or submitting raw
 * comma-separated text. Canonicalizes exact case-insensitive matches against `libraryTags`.
 */
export function commitAutocompleteTags(
  option: TagAutocompleteOption | null,
  rawInput: string,
  libraryTags: readonly TagCount[] = [],
): string[] {
  const parsed = parseTagDraftInput(rawInput);
  const canonicalByNorm = new Map<string, string>();
  for (const item of libraryTags) {
    const cleaned = cleanTagToken(item.name);
    const norm = normalizeSearchText(cleaned);
    if (norm && !canonicalByNorm.has(norm)) {
      canonicalByNorm.set(norm, cleaned);
    }
  }

  const rawList = [...parsed.committedPrefixTags];
  if (option) {
    rawList.push(option.name);
  } else if (parsed.activeToken) {
    rawList.push(parsed.activeToken);
  }

  const seen = new Set<string>();
  const result: string[] = [];
  for (const item of rawList) {
    const cleaned = cleanTagToken(item);
    const norm = normalizeSearchText(cleaned);
    if (!norm || seen.has(norm)) continue;
    seen.add(norm);
    result.push(canonicalByNorm.get(norm) ?? cleaned);
  }
  return result;
}

/**
 * Replaces the active trailing token with `option.name` for `Tab` completion while keeping
 * prior comma-separated prefix tags intact.
 */
export function tabCompleteTagDraft(option: TagAutocompleteOption, rawInput: string): string {
  const parsed = parseTagDraftInput(rawInput);
  if (parsed.committedPrefixTags.length === 0) {
    return option.name;
  }
  return [...parsed.committedPrefixTags, option.name].join(', ');
}

/**
 * Computes multi-select batch tagging context:
 * - `excludedTags`: tags already present on EVERY selected asset (case-insensitively)
 * - `suggestedTags`: deduplicated union of unapplied AI-suggested tags across the selection
 */
export function computeBatchTagContext(assets: readonly AssetRecord[]): {
  excludedTags: string[];
  suggestedTags: string[];
} {
  if (assets.length === 0) {
    return { excludedTags: [], suggestedTags: [] };
  }

  const tagCountsAcrossSelection = new Map<string, { display: string; count: number }>();
  const seenSuggested = new Set<string>();
  const suggestedTags: string[] = [];

  for (const asset of assets) {
    const assetTagNorms = new Set<string>();
    for (const raw of asset.tags) {
      const cleaned = cleanTagToken(raw);
      const norm = normalizeSearchText(cleaned);
      if (!norm || assetTagNorms.has(norm)) continue;
      assetTagNorms.add(norm);
      const existing = tagCountsAcrossSelection.get(norm);
      if (existing) {
        existing.count += 1;
      } else {
        tagCountsAcrossSelection.set(norm, { display: cleaned, count: 1 });
      }
    }
    for (const raw of asset.suggestedTags) {
      const cleaned = cleanTagToken(raw);
      const norm = normalizeSearchText(cleaned);
      if (!norm || seenSuggested.has(norm)) continue;
      seenSuggested.add(norm);
      suggestedTags.push(cleaned);
    }
  }

  const total = assets.length;
  const excludedTags = Array.from(tagCountsAcrossSelection.values())
    .filter((entry) => entry.count === total)
    .map((entry) => entry.display);

  return { excludedTags, suggestedTags };
}
