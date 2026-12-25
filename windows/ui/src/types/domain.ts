//! 1:1 TypeScript mirrors of `charkle-core` wire contracts and `charkle-platform-win` window types.

export const COCOA_EPOCH_OFFSET_SEC = 978_307_200;

/** Wire timestamp emitted by Rust `cocoa_date` (seconds since 2001-01-01T00:00:00Z) or ISO string. */
export type WireDate = number | string;

export function wireDateToMs(value: WireDate | null | undefined): number {
  if (value == null) return 0;
  if (typeof value === 'number') {
    return Math.round((value + COCOA_EPOCH_OFFSET_SEC) * 1000);
  }
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? parsed : 0;
}

export function msToCocoaSeconds(ms: number): number {
  return ms / 1000 - COCOA_EPOCH_OFFSET_SEC;
}

export function formatWireDate(value: WireDate | null | undefined): string {
  const ms = wireDateToMs(value);
  if (!ms) return '—';
  const d = new Date(ms);
  return d.toLocaleDateString('zh-CN', {
    year: 'numeric',
    month: 'short',
    day: 'numeric',
  });
}

export type MediaKind =
  | 'image'
  | 'animatedImage'
  | 'video'
  | 'audio'
  | 'document'
  | 'webBookmark'
  | 'designFile'
  | 'model3D';

export type AspectShape = 'landscape' | 'portrait' | 'square' | 'ultrawide';

export type SortOrder =
  | 'newest'
  | 'custom'
  | 'oldest'
  | 'nameAsc'
  | 'ratingDesc'
  | 'fileSizeDesc'
  | 'relevance';

export type GalleryLayoutMode =
  | 'verticalMasonry'
  | 'horizontalJustified'
  | 'galleryFilmstrip'
  | 'ringGallery'
  | 'compactList';

export type KnownSocialPlatform =
  | 'x'
  | 'threads'
  | 'bluesky'
  | 'xiaohongshu'
  | 'pixiv'
  | 'instagram'
  | 'youtube'
  | 'bilibili'
  | 'douyin';

/**
 * First-class social platform identifier with forward-compatible tolerance for unknown
 * future platform strings synced across clients.
 */
export type SocialPlatform = KnownSocialPlatform | (string & {});
export type SocialMediaAttachmentKind = 'photo' | 'video' | 'gif';

export function isVideoSocialPlatform(platform: SocialPlatform | string | null | undefined): boolean {
  return platform === 'youtube' || platform === 'bilibili';
}

export function isVerticalSocialFeedPlatform(
  platform: SocialPlatform | string | null | undefined,
): boolean {
  return platform === 'xiaohongshu' || platform === 'douyin';
}

export function isZeroDownloadVideoBookmark(
  post: Pick<SocialPostMetadata, 'platform' | 'hasVideo'> | null | undefined,
): boolean {
  if (!post) return false;
  return isVideoSocialPlatform(post.platform) || (post.platform === 'douyin' && Boolean(post.hasVideo));
}

const ATTACHED_VIDEO_EXT_RE = /\.(mp4|mov|m4v|webm|mkv|avi)$/i;

/**
 * True when an asset's bound original file is a video file (e.g. a `.mp4`/`.webm`/`.mov`
 * downloaded and merged directly onto a source website / social `webBookmark` asset).
 */
export function hasAttachedVideoFile(
  asset: Pick<AssetRecord, 'fileName' | 'mimeType'> | null | undefined,
): boolean {
  if (!asset) return false;
  if (typeof asset.mimeType === 'string' && asset.mimeType.toLowerCase().startsWith('video/')) {
    return true;
  }
  return typeof asset.fileName === 'string' && ATTACHED_VIDEO_EXT_RE.test(asset.fileName);
}

/** True when the asset has a locally cached video file on disk as its bound original. */
export function hasLocalVideoOriginal(
  asset: Pick<AssetRecord, 'fileName' | 'mimeType' | 'isLocalOriginalCached'> | null | undefined,
): boolean {
  return Boolean(asset?.isLocalOriginalCached) && hasAttachedVideoFile(asset);
}

/**
 * True when a `webBookmark` asset has a bound video original that can be played directly
 * through `charkle-media://localhost/original/<id>` (cached locally or on-demand from cloud).
 */
export function hasPlayableBoundVideo(
  asset:
    | Pick<
        AssetRecord,
        'mediaKind' | 'fileName' | 'mimeType' | 'isLocalOriginalCached' | 'driveFileID'
      >
    | null
    | undefined,
): boolean {
  if (!asset || asset.mediaKind !== 'webBookmark') return false;
  if (!hasAttachedVideoFile(asset)) return false;
  return Boolean(asset.isLocalOriginalCached || asset.driveFileID);
}

const CLIP_HEX_RE = /^#[0-9A-Fa-f]{6}$/;

/** Validates a 6-digit `#RRGGBB` clip marker color to prevent malformed CSS values. */
export function sanitizeClipColorHex(
  raw?: string | null,
  fallback = '#2A60E0',
): string {
  const trimmed = raw?.trim() ?? '';
  return CLIP_HEX_RE.test(trimmed) ? trimmed : fallback;
}

/**
 * True when an asset is a plain web bookmark (no GitHub repo, no social post, no attached video,
 * no clip annotations, no streamable video URL, and no rich webpage media/summary) that opens
 * directly in the system browser on Spacebar.
 */
export function isPlainWebBookmark(asset: AssetRecord | null | undefined): boolean {
  if (!asset || asset.mediaKind !== 'webBookmark') return false;
  if (asset.richMetadata?.githubRepo || asset.richMetadata?.socialPost) return false;
  if (hasAttachedVideoFile(asset)) return false;
  if ((asset.richMetadata?.videoClipAnnotations?.length ?? 0) > 0) return false;
  if (isStreamableVideoUrl(asset.sourceURL)) return false;
  const web = asset.richMetadata?.webPage;
  if (
    web &&
    ((web.attachments && web.attachments.length > 0) ||
      Boolean(web.summary?.trim()) ||
      Boolean(web.hasVideo))
  ) {
    return false;
  }
  return Boolean(asset.sourceURL && asset.sourceURL.trim().length > 0);
}

export function formatVideoDurationText(seconds: number | null | undefined): string | null {
  if (seconds == null || !Number.isFinite(seconds) || seconds <= 0) return null;
  const total = Math.round(seconds);
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  if (h > 0) {
    return `${h}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
  }
  return `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
}
export type SmartFolderMatchMode = 'all' | 'any';
export type NoteStyle = 'paper' | 'ink' | 'warm' | 'sage' | 'slate';
export type GroupTint = 'neutral' | 'sand' | 'sage' | 'slate' | 'terracotta' | 'ocean';
export type ThumbnailTier = 'grid520' | 'preview1400';

export interface LabColor {
  hex: string;
  l: number;
  a: number;
  b: number;
  proportion: number;
}

export interface GitHubRepoMetadata {
  owner: string;
  repo: string;
  fullName: string;
  ownerAvatarURL?: string | null;
  description?: string | null;
  language?: string | null;
  stars: number;
  forks: number;
  watchers?: number | null;
  openIssues?: number;
  licenseName?: string | null;
  license?: string | null;
  topics: string[];
  homepageURL?: string | null;
  defaultBranch?: string | null;
  avatarURL?: string | null;
  openGraphImageURL?: string | null;
  readmeMarkdown?: string | null;
  fetchedAt?: WireDate | null;
}

export interface SocialMediaAttachment {
  id: string;
  kind: SocialMediaAttachmentKind;
  url: string;
  thumbnailURL?: string | null;
}

export interface SocialPostMetadata {
  platform: SocialPlatform;
  authorName: string;
  authorHandle: string;
  authorAvatarURL?: string | null;
  publishedAtText?: string | null;
  bodyText: string;
  quotedAuthor?: string | null;
  quotedText?: string | null;
  articleTitle?: string | null;
  mediaURLs: string[];
  mediaThumbnailURLs: string[];
  attachments: SocialMediaAttachment[];
  hasVideo: boolean;
  videoURL?: string | null;
  replyCount?: number | null;
  repostCount?: number | null;
  likeCount?: number | null;
  viewCount?: number | null;
  originalURL: string;
  mediaFetchFailed?: boolean;
  videoDurationSeconds?: number | null;
  videoSummary?: string | null;
  videoOutline?: string[];
  videoID?: string | null;
  videoCID?: number | null;
}

export interface WebPageRichMetadata {
  siteName?: string | null;
  authorName?: string | null;
  publishedAtText?: string | null;
  summary?: string | null;
  attachments: SocialMediaAttachment[];
  hasVideo?: boolean;
  durationSeconds?: number | null;
  canonicalURL?: string | null;
}

export interface PureRefImportResult {
  sceneName: string;
  formatVersion: string;
  usedFallbackExtraction: boolean;
  importedAssets: AssetRecord[];
  rootFolderID?: string | null;
  createdBoardID?: string | null;
  createdBoardTitle?: string | null;
  importedNoteCount: number;
  skippedMissingLinkCount: number;
}

export interface PureRefExportReport {
  filePath: string;
  imageCount: number;
  placementCount: number;
  noteCount: number;
  skippedCount: number;
  byteCount: number;
}

export interface BatchLinkMediaExtractionReport {
  sourceAssetCount: number;
  extractedAssets: AssetRecord[];
  failedCount: number;
  skippedCount: number;
}

/**
 * Formats a clean social handle subtitle, omitting empty handles, internal Xiaohongshu 24-hex
 * userIds, internal Douyin sec_uid / long numeric UIDs, generic platform tokens, or duplicate nicknames.
 */
export function formatSocialDisplayHandle(
  post: Pick<SocialPostMetadata, 'platform' | 'authorName' | 'authorHandle'>,
): string | null {
  const clean = (post.authorHandle ?? '').trim().replace(/^@+/, '').trim();
  if (!clean) return null;
  const authorName = (post.authorName ?? '').trim();
  const lower = clean.toLowerCase();
  if (post.platform === 'xiaohongshu') {
    if (/^[0-9a-f]{24}$/i.test(clean) || lower === 'xiaohongshu' || clean === authorName) {
      return null;
    }
  }
  if (post.platform === 'douyin') {
    const isInternalSecUid = /^MS4wLjAB[A-Za-z0-9_-]{12,}$/.test(clean);
    const isLongNumericUid = /^\d{12,}$/.test(clean);
    if (
      isInternalSecUid ||
      isLongNumericUid ||
      lower === 'douyin' ||
      lower === 'iesdouyin' ||
      clean === authorName
    ) {
      return null;
    }
    return clean.startsWith('抖音号') ? clean : `抖音号 ${clean}`;
  }
  if (post.platform === 'bilibili') {
    if (clean === authorName || lower === 'bilibili') {
      return null;
    }
    return clean.startsWith('UP ') ? clean : `@${clean}`;
  }
  if (post.platform === 'youtube') {
    if (clean === authorName || lower === 'youtube' || /^UC[A-Za-z0-9_-]{18,}$/.test(clean)) {
      return null;
    }
  }
  return `@${clean}`;
}

/**
 * Routes Xiaohongshu CDN URLs through `/proxy-xhs` (Referer injection) and X/Twitter, Bluesky,
 * Threads, YouTube, Bilibili, and Douyin CDN URLs through `/proxy-social` (local retry + disk cache)
 * so WebView2 renders social & video bookmark covers/avatars reliably even offline or with hotlink rules.
 */
export function resolveSocialMediaUrl(
  rawUrl: string | null | undefined,
  isTauri: boolean,
): string | undefined {
  const trimmed = rawUrl?.trim();
  if (!trimmed) return undefined;
  if (!isTauri) return trimmed;
  try {
    const parsed = new URL(trimmed);
    if (parsed.protocol !== 'https:') return trimmed;
    const host = parsed.hostname.toLowerCase();
    if (
      host === 'xhscdn.com' ||
      host.endsWith('.xhscdn.com') ||
      host === 'xiaohongshu.com' ||
      host.endsWith('.xiaohongshu.com')
    ) {
      return `http://charkle-media.localhost/proxy-xhs?url=${encodeURIComponent(trimmed)}`;
    }
    if (
      host === 'twimg.com' ||
      host.endsWith('.twimg.com') ||
      host === 'bsky.app' ||
      host.endsWith('.bsky.app') ||
      host === 'bsky.social' ||
      host.endsWith('.bsky.social') ||
      host === 'cdninstagram.com' ||
      host.endsWith('.cdninstagram.com') ||
      host === 'fbcdn.net' ||
      host.endsWith('.fbcdn.net') ||
      host === 'pximg.net' ||
      host.endsWith('.pximg.net') ||
      host === 'pinimg.com' ||
      host.endsWith('.pinimg.com') ||
      host === 'hdslb.com' ||
      host.endsWith('.hdslb.com') ||
      host === 'ytimg.com' ||
      host.endsWith('.ytimg.com') ||
      host === 'ggpht.com' ||
      host.endsWith('.ggpht.com') ||
      host === 'bilivideo.com' ||
      host.endsWith('.bilivideo.com') ||
      host === 'bilivideo.cn' ||
      host.endsWith('.bilivideo.cn') ||
      host === 'douyinpic.com' ||
      host.endsWith('.douyinpic.com') ||
      host === 'byteimg.com' ||
      host.endsWith('.byteimg.com') ||
      host === 'ibytedtos.com' ||
      host.endsWith('.ibytedtos.com') ||
      host === 'zjcdn.com' ||
      host.endsWith('.zjcdn.com') ||
      host === 'snssdk.com' ||
      host.endsWith('.snssdk.com') ||
      host === 'amemv.com' ||
      host.endsWith('.amemv.com') ||
      host === 'pstatp.com' ||
      host.endsWith('.pstatp.com')
    ) {
      return `http://charkle-media.localhost/proxy-social?url=${encodeURIComponent(trimmed)}`;
    }
  } catch {
    // Preserve raw URL if not parseable as absolute URL
  }
  return trimmed;
}

/**
 * Returns every extractable photo/GIF/video attachment across social posts, zero-download video
 * bookmarks (YouTube, Bilibili, Douyin), and rich webpages (`richMetadata.webPage.attachments`).
 */
export function extractableLinkAttachments(
  asset: AssetRecord | null | undefined,
): SocialMediaAttachment[] {
  if (!asset) return [];
  const post = asset.richMetadata?.socialPost;
  if (post) {
    if (post.attachments && post.attachments.length > 0) {
      return post.attachments;
    }
    const items: SocialMediaAttachment[] = [];
    const seen = new Set<string>();
    if (post.videoURL && post.videoURL.trim()) {
      const url = post.videoURL.trim();
      seen.add(url);
      items.push({
        id: 'video-0',
        kind: 'video',
        url,
        thumbnailURL: post.mediaThumbnailURLs?.[0] ?? null,
      });
    }
    for (let i = 0; i < (post.mediaURLs ?? []).length; i += 1) {
      const url = post.mediaURLs[i]?.trim();
      if (!url || seen.has(url)) continue;
      seen.add(url);
      const lower = url.toLowerCase();
      const isVid =
        lower.includes('.mp4') ||
        lower.includes('.m3u8') ||
        lower.includes('/ext_tw_video/') ||
        lower.includes('/amplify_video/') ||
        lower.includes('video.twimg.com') ||
        lower.includes('douyinvod.com') ||
        lower.includes('/aweme/v1/play/');
      items.push({
        id: `media-${i}`,
        kind: isVid ? 'video' : 'photo',
        url,
        thumbnailURL: post.mediaThumbnailURLs?.[i] ?? null,
      });
    }
    if (items.length === 0 && isZeroDownloadVideoBookmark(post) && post.originalURL?.trim()) {
      items.push({
        id: 'video-bookmark-0',
        kind: 'video',
        url: post.originalURL.trim(),
        thumbnailURL: post.mediaThumbnailURLs?.[0] ?? post.mediaURLs?.[0] ?? null,
      });
    }
    return items;
  }
  const web = asset.richMetadata?.webPage;
  if (web && Array.isArray(web.attachments) && web.attachments.length > 0) {
    return web.attachments;
  }
  if (web?.hasVideo) {
    const url = web.canonicalURL?.trim() || asset.sourceURL?.trim();
    if (url) {
      return [
        {
          id: 'web-video-0',
          kind: 'video',
          url,
          thumbnailURL: null,
        },
      ];
    }
  }
  if (
    asset.mediaKind === 'webBookmark' &&
    !asset.richMetadata?.githubRepo &&
    asset.sourceURL?.trim() &&
    isStreamableVideoUrl(asset.sourceURL)
  ) {
    return [
      {
        id: 'web-video-0',
        kind: 'video',
        url: asset.sourceURL.trim(),
        thumbnailURL: null,
      },
    ];
  }
  return [];
}

export interface PhotoExifMetadata {
  cameraMake?: string | null;
  cameraModel?: string | null;
  lensModel?: string | null;
  capturedAt?: string | null;
  exposureTime?: string | null;
  fNumber?: number | null;
  iso?: number | null;
  focalLengthMM?: number | null;
  focalLength35mm?: number | null;
  exposureBiasEV?: number | null;
  meteringMode?: string | null;
  flashFired?: boolean | null;
  whiteBalance?: string | null;
  colorProfile?: string | null;
  bitDepth?: number | null;
  dpiWidth?: number | null;
  dpiHeight?: number | null;
  software?: string | null;
  artist?: string | null;
  copyright?: string | null;
  latitude?: number | null;
  longitude?: number | null;
  altitudeMeters?: number | null;
}

export interface AIGenerationMetadata {
  generator?: string | null;
  prompt?: string | null;
  negativePrompt?: string | null;
  modelName?: string | null;
  modelHash?: string | null;
  sampler?: string | null;
  scheduler?: string | null;
  steps?: number | null;
  cfgScale?: number | null;
  seed?: string | null;
  sizeText?: string | null;
  clipSkip?: number | null;
  loras: string[];
  extraParameters: Record<string, string>;
  rawParameters?: string | null;
}

export interface VideoTechnicalMetadata {
  containerFormat?: string | null;
  mimeType?: string | null;
  width?: number | null;
  height?: number | null;
  durationSeconds?: number | null;
  fileSizeBytes?: number | null;
  overallBitrateBps?: number | null;
  videoCodec?: string | null;
  videoProfile?: string | null;
  videoBitrateBps?: number | null;
  frameRate?: number | null;
  bitDepth?: number | null;
  colorSpace?: string | null;
  audioCodec?: string | null;
  audioBitrateBps?: number | null;
  audioSampleRate?: number | null;
  audioChannels?: number | null;
  qualityLabel?: string | null;
}

export interface VideoStreamMetadataEvent {
  streamUrl: string;
  metadata: VideoTechnicalMetadata;
}

export type ActiveVideoPlaybackMode =
  | 'localFile'
  | 'boundLocal'
  | 'onlineStream'
  | 'embedPlayer'
  | 'socialAttachment';

export interface ActiveVideoPlaybackState {
  assetId: string;
  playbackMode: ActiveVideoPlaybackMode;
  streamUrl?: string | null;
  attachmentIndex?: number | null;
  attachmentCount?: number | null;
  isPlaying?: boolean;
  metadata: VideoTechnicalMetadata;
}

export interface VideoClipAnnotation {
  id: string;
  startSeconds: number;
  endSeconds: number;
  title?: string | null;
  note: string;
  colorHex?: string | null;
  hasThumbnail?: boolean;
  createdAt: WireDate;
  updatedAt: WireDate;
}

export interface VideoClipAnnotationDraftInput {
  clipId?: string | null;
  startSeconds: number;
  endSeconds: number;
  title?: string | null;
  note: string;
  colorHex?: string | null;
  thumbnailBase64?: string | null;
  removeThumbnail?: boolean;
}

export type DocumentFormatFamily =
  | 'docx'
  | 'xlsx'
  | 'pptx'
  | 'pdf'
  | 'markdown'
  | 'plainText'
  | 'legacyOffice'
  | 'epub'
  | 'ofd'
  | 'other'
  | (string & {});

export interface AssetVersionStackMetadata {
  groupID: string;
  versionNumber: number;
  parentAssetID?: string | null;
  versionLabel?: string | null;
  editorName?: string | null;
  changeNote?: string | null;
  isPinnedPrimary: boolean;
}

export interface DocumentDiffSummary {
  comparedToAssetID: string;
  addedBlocks: number;
  removedBlocks: number;
  modifiedBlocks: number;
  movedBlocks: number;
  highRiskNumberChanges: number;
  highRiskDateChanges: number;
  minimapBuckets: number[];
}

export interface DocumentRichMetadata {
  formatFamily: DocumentFormatFamily;
  wordCount: number;
  pageCount: number;
  sheetNames: string[];
  hasNativeRevisions: boolean;
  hasTextLayer: boolean;
  diffSummary?: DocumentDiffSummary | null;
}

export type DocumentBlockKind =
  | 'heading'
  | 'paragraph'
  | 'listItem'
  | 'table'
  | 'codeBlock'
  | 'quote'
  | 'slide'
  | 'pageBreak';

export interface DocumentTrackRevisionSpan {
  id: string;
  kind: 'inserted' | 'deleted';
  text: string;
  author?: string | null;
  dateText?: string | null;
}

export interface DocumentBlock {
  id: string;
  index: number;
  kind: DocumentBlockKind;
  headingLevel?: number | null;
  sectionTitle?: string | null;
  text: string;
  tableRows: string[][];
  pageNumber?: number | null;
  nativeRevisions: DocumentTrackRevisionSpan[];
  commentIDs: string[];
  isProtectedComplex: boolean;
  protectionReason?: string | null;
  xmlParagraphIndex?: number | null;
}

export interface SpreadsheetRow {
  id: string;
  rowNumber: number;
  values: string[];
  formulasByCol: Record<number, string>;
}

export interface SpreadsheetSheet {
  name: string;
  sheetIndex: number;
  headers: string[];
  rows: SpreadsheetRow[];
  columnCount: number;
  suggestedPrimaryKeyCol?: number | null;
}

export interface DocumentComment {
  id: string;
  author: string;
  dateText?: string | null;
  text: string;
  anchorBlockIndex?: number | null;
  anchorExcerpt?: string | null;
}

export interface StructuredDocumentPayload {
  assetID: string;
  formatFamily: DocumentFormatFamily;
  title: string;
  authorOrEditor?: string | null;
  wordCount: number;
  pageCount: number;
  hasTextLayer: boolean;
  hasNativeRevisions: boolean;
  isRedHeaderStyle: boolean;
  blocks: DocumentBlock[];
  sheets: SpreadsheetSheet[];
  comments: DocumentComment[];
  plainText: string;
}

export type VersionStackMatchReason = 'exactStem' | 'contentSimHash' | 'stemAndSimHash';

export interface VersionStackCandidate {
  targetGroupID: string;
  targetAssetID: string;
  targetTitle: string;
  targetFolderID?: string | null;
  nextVersionNumber: number;
  suggestedEditorName?: string | null;
  suggestedVersionLabel?: string | null;
  normalizedStem: string;
  similarityScore: number;
  matchReason: VersionStackMatchReason;
  existingStackExists: boolean;
}

export type VersionStackAction = 'join' | 'create' | 'setPrimary' | 'unstack' | 'updateMeta';

export interface VersionStackMutation {
  action: VersionStackAction;
  assetIDs: string[];
  targetAssetOrGroupID?: string | null;
  primaryAssetID?: string | null;
  editorName?: string | null;
  changeNote?: string | null;
  versionLabel?: string | null;
  pinAsPrimary?: boolean;
  adoptTargetFolder?: boolean;
}

export type DocumentDiffRiskFlag =
  | 'numberOrCurrency'
  | 'dateOrDeadline'
  | 'tableMutation'
  | 'nativeRevisionOrComment';

export type DocumentDiffChangeKind = 'unchanged' | 'added' | 'removed' | 'modified' | 'moved';

export interface DocumentInlineDiffToken {
  id: string;
  kind: 'equal' | 'inserted' | 'deleted';
  text: string;
  isHighRiskNumber: boolean;
  isHighRiskDate: boolean;
}

export interface DocumentHighRiskValuePair {
  id: string;
  flag: DocumentDiffRiskFlag;
  oldValue?: string | null;
  newValue?: string | null;
}

export interface DocumentTableCellDiff {
  id: string;
  rowIndex: number;
  colIndex: number;
  rowKey?: string | null;
  columnHeader?: string | null;
  changeKind: DocumentDiffChangeKind;
  oldValue?: string | null;
  newValue?: string | null;
  oldFormula?: string | null;
  newFormula?: string | null;
  riskFlags: DocumentDiffRiskFlag[];
}

export interface DocumentDiffHunk {
  id: string;
  hunkIndex: number;
  changeKind: DocumentDiffChangeKind;
  blockKind: DocumentBlockKind;
  sectionTitle?: string | null;
  baseBlockIndex?: number | null;
  targetBlockIndex?: number | null;
  movedFromIndex?: number | null;
  movedToIndex?: number | null;
  pageNumber?: number | null;
  baseText?: string | null;
  targetText?: string | null;
  baseTableRows: string[][];
  targetTableRows: string[][];
  inlineTokens: DocumentInlineDiffToken[];
  tableCellDiffs: DocumentTableCellDiff[];
  highRiskPairs: DocumentHighRiskValuePair[];
  riskFlags: DocumentDiffRiskFlag[];
  isProtectedComplex: boolean;
  protectionReason?: string | null;
  baseXMLParagraphIndex?: number | null;
  targetXMLParagraphIndex?: number | null;
}

export interface SpreadsheetRowDiff {
  id: string;
  changeKind: DocumentDiffChangeKind;
  primaryKeyValue: string;
  baseRowNumber?: number | null;
  targetRowNumber?: number | null;
  baseValues: string[];
  targetValues: string[];
  cellDiffs: DocumentTableCellDiff[];
  riskFlags: DocumentDiffRiskFlag[];
}

export interface SpreadsheetSheetDiff {
  sheetName: string;
  changeKind: DocumentDiffChangeKind;
  headers: string[];
  primaryKeyCol?: number | null;
  primaryKeyHeader?: string | null;
  candidatePrimaryKeyCols: number[];
  addedRowCount: number;
  removedRowCount: number;
  modifiedRowCount: number;
  highRiskCellCount: number;
  rowDiffs: SpreadsheetRowDiff[];
}

export interface DocumentCommentDiff {
  id: string;
  changeKind: DocumentDiffChangeKind;
  comment: DocumentComment;
}

export type DocumentMergeChoice = 'keepBase' | 'acceptTarget' | 'customText';

export interface DocumentMergeDecision {
  hunkID: string;
  choice: DocumentMergeChoice;
  customText?: string | null;
}

export interface DocumentComparisonReport {
  baseAssetID: string;
  targetAssetID: string;
  baseTitle: string;
  targetTitle: string;
  formatFamily: DocumentFormatFamily;
  summary: DocumentDiffSummary;
  hunks: DocumentDiffHunk[];
  sheetDiffs: SpreadsheetSheetDiff[];
  commentDiffs: DocumentCommentDiff[];
  usedOCR: boolean;
  supportsVisualPageOverlay: boolean;
  canSynthesizeTwoWay: boolean;
  synthesisUnavailableReason?: string | null;
}

export interface SynthesizeDocumentResult {
  createdAsset: AssetRecord;
  updatedStackAssets: AssetRecord[];
}

const BOILERPLATE_VERSION_STRINGS = new Set([
  '基于差异审阅合成',
  '本机',
  '初稿',
  '修订版',
]);

const LEADING_VERSION_PREFIX_RE =
  /^(?:v|ver|version)\s*\d+(?:\.\d+)?(?![A-Za-z0-9])[\s·•:：\-—_]*/i;

export function strippingRedundantVersionPrefix(raw: string): string {
  let current = raw.trim();
  for (let i = 0; i < 4; i += 1) {
    if (!current) break;
    const next = current.replace(LEADING_VERSION_PREFIX_RE, '').trim();
    if (next === current) break;
    current = next;
  }
  return current;
}

export function cleanVersionTimelineNote(
  changeNote?: string | null,
  versionLabel?: string | null,
): string | null {
  for (const rawCandidate of [changeNote, versionLabel]) {
    if (!rawCandidate) continue;
    let cleaned = strippingRedundantVersionPrefix(rawCandidate).trim();
    if (
      (cleaned.startsWith('(') && cleaned.endsWith(')')) ||
      (cleaned.startsWith('（') && cleaned.endsWith('）'))
    ) {
      cleaned = cleaned.slice(1, -1).trim();
    }
    if (!cleaned || cleaned.includes('净版') || BOILERPLATE_VERSION_STRINGS.has(cleaned)) {
      continue;
    }
    return cleaned;
  }
  return null;
}

export function cleanVersionEditorName(
  rawEditor?: string | null,
  alreadyShownNote?: string | null,
): string | null {
  if (!rawEditor) return null;
  const trimmed = rawEditor.trim();
  if (!trimmed || trimmed.includes('净版') || BOILERPLATE_VERSION_STRINGS.has(trimmed)) {
    return null;
  }
  if (alreadyShownNote && trimmed.toLowerCase() === alreadyShownNote.toLowerCase()) {
    return null;
  }
  return trimmed;
}

export function sortedVersionStack(siblings: readonly AssetRecord[]): AssetRecord[] {
  return [...siblings].sort((lhs, rhs) => {
    const lv = lhs.richMetadata?.versionStack?.versionNumber ?? 1;
    const rv = rhs.richMetadata?.versionStack?.versionNumber ?? 1;
    if (lv !== rv) return lv - rv;
    const lc = wireDateToMs(lhs.createdAt);
    const rc = wireDateToMs(rhs.createdAt);
    if (lc !== rc) return lc - rc;
    return lhs.id.localeCompare(rhs.id);
  });
}

export function resolvePrimaryVersionAsset(siblings: readonly AssetRecord[]): AssetRecord | null {
  if (siblings.length === 0) return null;
  const ordered = sortedVersionStack(siblings);
  for (let i = ordered.length - 1; i >= 0; i -= 1) {
    if (ordered[i]?.richMetadata?.versionStack?.isPinnedPrimary) {
      return ordered[i]!;
    }
  }
  return ordered[ordered.length - 1] ?? null;
}

export function newerThanPrimaryCount(siblings: readonly AssetRecord[]): number {
  const primary = resolvePrimaryVersionAsset(siblings);
  const primaryVer = primary?.richMetadata?.versionStack?.versionNumber;
  if (primaryVer == null) return 0;
  return siblings.filter((a) => (a.richMetadata?.versionStack?.versionNumber ?? 0) > primaryVer)
    .length;
}

export function totalDiffChangedBlocks(summary?: DocumentDiffSummary | null): number {
  if (!summary) return 0;
  return (
    (summary.addedBlocks ?? 0) +
    (summary.removedBlocks ?? 0) +
    (summary.modifiedBlocks ?? 0) +
    (summary.movedBlocks ?? 0)
  );
}

export function areMediaKindsStackCompatible(a: MediaKind, b: MediaKind): boolean {
  if (a === b) return true;
  const visual = new Set<MediaKind>(['image', 'animatedImage', 'designFile']);
  return visual.has(a) && visual.has(b);
}

export function formatVersionShortTimestamp(value: WireDate | null | undefined): string {
  const ms = wireDateToMs(value);
  if (!ms) return '—';
  const d = new Date(ms);
  const mm = String(d.getMonth() + 1).padStart(2, '0');
  const dd = String(d.getDate()).padStart(2, '0');
  const hh = String(d.getHours()).padStart(2, '0');
  const min = String(d.getMinutes()).padStart(2, '0');
  return `${mm}-${dd} ${hh}:${min}`;
}

export function previewMergedDocumentText(
  report: DocumentComparisonReport,
  preferTargetAsTemplate: boolean,
  decisions: readonly DocumentMergeDecision[],
): string {
  const byHunk = new Map<string, DocumentMergeDecision>(decisions.map((d) => [d.hunkID, d]));
  const defaultChoice: DocumentMergeChoice = preferTargetAsTemplate ? 'acceptTarget' : 'keepBase';
  const lines: string[] = [];
  for (const hunk of report.hunks) {
    if (hunk.isProtectedComplex) {
      const fallback = preferTargetAsTemplate
        ? (hunk.targetText ?? hunk.baseText)
        : (hunk.baseText ?? hunk.targetText);
      if (fallback != null) lines.push(fallback);
      continue;
    }
    const decision = byHunk.get(hunk.id);
    const choice = decision?.choice ?? defaultChoice;
    if (choice === 'keepBase') {
      if (hunk.baseText != null) lines.push(hunk.baseText);
    } else if (choice === 'acceptTarget') {
      if (hunk.targetText != null) lines.push(hunk.targetText);
    } else if (choice === 'customText') {
      if (decision?.customText != null) lines.push(decision.customText);
    }
  }
  return lines.join('\n\n');
}

export interface AssetRichMetadata {
  githubRepo?: GitHubRepoMetadata | null;
  socialPost?: SocialPostMetadata | null;
  webPage?: WebPageRichMetadata | null;
  photoExif?: PhotoExifMetadata | null;
  aiGeneration?: AIGenerationMetadata | null;
  textExcerpt?: string | null;
  isMarkdown?: boolean;
  model3DFormat?: string | null;
  videoClipAnnotations?: VideoClipAnnotation[];
  videoMetadata?: VideoTechnicalMetadata | null;
  versionStack?: AssetVersionStackMetadata | null;
  document?: DocumentRichMetadata | null;
}

export interface AssetRecord {
  id: string;
  driveFileID?: string | null;
  contentHash: string;
  folderID?: string | null;
  mediaKind: MediaKind;
  mimeType: string;
  title: string;
  fileName: string;
  notes: string;
  tags: string[];
  suggestedTags: string[];
  rating: number;
  pixelWidth: number;
  pixelHeight: number;
  durationSeconds?: number | null;
  fileSizeBytes: number;
  dominantColors: LabColor[];
  waveformPeaks: number[];
  sourceURL?: string | null;
  sourceDomain?: string | null;
  ocrText?: string | null;
  aiDescription?: string | null;
  richMetadata?: AssetRichMetadata | null;
  pinnedOffline: boolean;
  isLocalOriginalCached: boolean;
  linkedOriginalPath?: string | null;
  isTrashed: boolean;
  createdAt: WireDate;
  updatedAt: WireDate;
  lastOpenedAt?: WireDate | null;
  updatedHLC: number;
}

export interface FolderRecord {
  id: string;
  driveFolderID?: string | null;
  name: string;
  parentID?: string | null;
  sortOrder: number;
  assetCount: number;
  colorHex?: string | null;
  customSymbol?: string | null;
  createdAt: WireDate;
  updatedAt: WireDate;
}

export interface SmartFolderRule {
  matchMode: SmartFolderMatchMode;
  tags: string[];
  descriptionQuery: string;
  colorHexes: string[];
  colorTolerance: number;
  mediaKinds: MediaKind[];
  minRating: number;
}

export interface SmartFolderRecord {
  id: string;
  name: string;
  colorHex?: string | null;
  rule: SmartFolderRule;
  sortOrder: number;
  createdAt: WireDate;
  updatedAt: WireDate;
}

export interface TagCount {
  name: string;
  count: number;
}

export interface FilterCriteria {
  searchQuery: string;
  kinds: MediaKind[];
  selectedColorHex: string | null;
  colorTolerance: number;
  shape: AspectShape | null;
  minRating: number;
  tags: string[];
  folderID: string | null;
  includeSubfolders: boolean;
  onlyInbox: boolean;
  onlyUntagged: boolean;
  onlyRecentDays: number | null;
  onlyPinnedOffline: boolean;
  includeTrashed: boolean;
  onlyTrashed: boolean;
  sortBy: SortOrder;
}

export function createDefaultFilterCriteria(
  overrides: Partial<FilterCriteria> = {},
): FilterCriteria {
  return {
    searchQuery: '',
    kinds: [],
    selectedColorHex: null,
    colorTolerance: 28,
    shape: null,
    minRating: 0,
    tags: [],
    folderID: null,
    includeSubfolders: false,
    onlyInbox: false,
    onlyUntagged: false,
    onlyRecentDays: null,
    onlyPinnedOffline: false,
    includeTrashed: false,
    onlyTrashed: false,
    sortBy: 'newest',
    ...overrides,
  };
}

export type FolderAssignment = 'unchanged' | 'inbox' | { folder: string };

export interface AssetBatchPatch {
  assetIDs: string[];
  title?: string | null;
  notes?: string | null;
  rating?: number | null;
  addTags?: string[];
  removeTags?: string[];
  acceptSuggestedTags?: boolean;
  dismissSuggestedTags?: string[];
  folderAssignment?: FolderAssignment;
  pinnedOffline?: boolean | null;
  isTrashed?: boolean | null;
  propagateToVersionStack?: boolean;
}

export type QuickJumpKind = 'folder' | 'moodboard' | 'tag' | 'asset';

export interface QuickJumpMatch {
  id: string;
  kind: QuickJumpKind;
  title: string;
  subtitle: string;
  targetUUID?: string | null;
  tagName?: string | null;
  score: number;
}

export interface ScoredAsset {
  asset: AssetRecord;
  score: number;
  matchReasons: string[];
}

export interface FolderSuggestion {
  folderID: string;
  folderName: string;
  confidence: number;
  reason: string;
}

export interface BoardPoint {
  x: number;
  y: number;
}

export interface BoardRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface NormalizedCropRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

export type EditorialStyle = 'balanced' | 'magazine' | 'compact';

export interface AutoLayoutConfig {
  columns: number;
  spacing: number;
  style: EditorialStyle;
  showPaletteStrip: boolean;
}

export type BoardLayoutMode =
  | { autoEditorial: { _0: AutoLayoutConfig } }
  | { freeform: Record<string, never> };

export function isAutoEditorialMode(
  mode: BoardLayoutMode,
): mode is { autoEditorial: { _0: AutoLayoutConfig } } {
  return 'autoEditorial' in mode;
}

export type BoardNodeKind =
  | {
      assetRef: {
        assetID: string;
        crop?: NormalizedCropRect | null;
        weight: number;
        autoplayLoop: boolean;
      };
    }
  | {
      note: {
        title?: string | null;
        text: string;
        style: NoteStyle;
        fontSize: number;
      };
    }
  | {
      groupFrame: {
        title: string;
        tint: GroupTint;
      };
    }
  | {
      paletteStrip: {
        colors: LabColor[];
        autoSyncWithBoard: boolean;
      };
    };

export interface BoardNode {
  id: string;
  kind: BoardNodeKind;
  frame: BoardRect;
  zIndex: number;
  rotationDegrees: number;
  flipHorizontal: boolean;
  flipVertical: boolean;
  isLocked: boolean;
  editorialOrder: number;
  updatedAt: WireDate;
}

export type ConnectorAnchor = 'auto' | 'top' | 'bottom' | 'leading' | 'trailing';
export type ConnectorStyle = 'curved' | 'elbow' | 'straight';

export interface BoardConnector {
  id: string;
  fromNodeID: string;
  fromAnchor: ConnectorAnchor;
  fromNormalizedPoint?: BoardPoint | null;
  toNodeID: string;
  toAnchor: ConnectorAnchor;
  toNormalizedPoint?: BoardPoint | null;
  label?: string | null;
  colorHex: string;
  style: ConnectorStyle;
  dashed: boolean;
  updatedAt: WireDate;
}

export interface InkStrokePoint {
  x: number;
  y: number;
  pressure: number;
}

export interface InkStroke {
  id: string;
  points: InkStrokePoint[];
  colorHex: string;
  lineWidth: number;
  opacity: number;
  zIndex: number;
  createdAt: WireDate;
}

export interface MoodboardSummary {
  id: string;
  title: string;
  subtitle: string;
  mode?: BoardLayoutMode;
  itemCount: number;
  previewAssetIDs: string[];
  paletteHexes: string[];
  pinnedOffline: boolean;
  updatedAt: WireDate;
}

export interface MoodboardDocument {
  id: string;
  title: string;
  subtitle: string;
  mode: BoardLayoutMode;
  nodes: BoardNode[];
  connectors: BoardConnector[];
  inkStrokes: InkStroke[];
  extractedPalette: LabColor[];
  candidateAssetIDs: string[];
  pinnedOffline: boolean;
  viewportCenter: BoardPoint;
  viewportZoom: number;
  createdAt: WireDate;
  updatedAt: WireDate;
  updatedHLC: number;
}

export type MoodboardAgentPhase =
  | 'planning'
  | 'retrieving'
  | 'inspectingVisuals'
  | 'composing'
  | 'verifying'
  | 'repairing'
  | 'completed'
  | 'fallbackOffline';

export type MoodboardAgentStepStatus = 'running' | 'done' | 'warning';

export interface MoodboardAgentStep {
  id: string;
  phase: MoodboardAgentPhase;
  title: string;
  detail: string;
  status: MoodboardAgentStepStatus;
  timestamp: WireDate;
}

export interface MoodboardSectionDraft {
  id: string;
  title: string;
  tint: GroupTint;
  rationale: string;
  assetIDs: string[];
  heroAssetIDs: string[];
}

export interface MoodboardCurationRequest {
  prompt: string;
  seedAssetIDs: string[];
  scopeFolderIDs: string[];
  requiredTags: string[];
  targetPalette: LabColor[];
  colorTolerance: number;
  preferredCount: number;
  candidateCount: number;
  layoutStyle: EditorialStyle;
  useFreeformLayout: boolean;
  includeCuratorNotes: boolean;
  excludedAssetIDs: string[];
  lockedAssetIDs: string[];
  existingBoard?: MoodboardDocument | null;
  refinementInstruction?: string | null;
  autoFocusDetailCrop: boolean;
}

export interface MoodboardProposal {
  draftDocument: MoodboardDocument;
  primaryMatches: ScoredAsset[];
  candidatePool: ScoredAsset[];
  extractedPalette: LabColor[];
  usedCloudAi: boolean;
  curatedSummary: string;
  agentTrace: MoodboardAgentStep[];
  sections: MoodboardSectionDraft[];
  rejectedSummary?: string | null;
  cachedVisualInsightsCount: number;
}

export type BoardImageFormat = 'png' | 'jpeg' | 'pdf';
export type BoardExportBackground = 'matchAppearance' | 'light' | 'dark' | 'transparent';

export interface MoodboardExportOptions {
  scale: number;
  format: BoardImageFormat;
  includeAnnotations: boolean;
  includePaletteStrip: boolean;
  darkAppearance: boolean;
  background?: BoardExportBackground;
  padding?: number;
  containerWidth: number;
  exportSelectionOnly?: boolean;
  selectedNodeIds?: string[];
}

export interface MoodboardExportReport {
  byteLength: number;
  width: number;
  height: number;
  requestedScale: number;
  effectiveScale: number;
  wasDownscaled: boolean;
  format: BoardImageFormat;
  transparentBackground: boolean;
}

export interface BoardFragmentClipboardResult {
  copiedFiles: number;
  totalAssets: number;
  fragmentWritten: boolean;
}

export interface FigmaBridgeExportReport {
  objectCount: number;
  imageCount: number;
  noteCount: number;
  groupCount: number;
  paletteCount: number;
  connectorCount: number;
  strokeCount: number;
  reviewCount: number;
  bundlePath: string;
}

export interface EditorialLayoutResult {
  frames: Record<string, BoardRect>;
  orderedNodeIds: string[];
  contentSize: { width: number; height: number };
  columnWidth: number;
  columnCount: number;
}

export type DriveTransportMode =
  | 'directAPIWithGDirect'
  | 'iCloudDrive'
  | 'webDAV'
  | 'gdirectMount'
  | 'localOnly';

export const LEGACY_PRIMARY_BACKEND_ID = '00000000-0000-0000-0000-000000000001';

export interface ICloudDriveAvailability {
  isUbiquityContainerAvailable: boolean;
  ubiquityDocumentsPath?: string | null;
  systemCloudDocsPath?: string | null;
  defaultDisplayLocation: string;
}

export interface SyncBackendProfile {
  id: string;
  name: string;
  mode: DriveTransportMode;
  isEnabled: boolean;
  isPrimary: boolean;
  rootFolderName: string;
  sharedFolderURLOrID: string;
  mountPath: string;
  selectedGDirectAccount?: string | null;
  useGDirectIPAcceleration: boolean;
  iCloudFolderName: string;
  iCloudCustomFolderPath: string;
  iCloudContainerIdentifier: string;
  webDAVServerURL: string;
  webDAVUsername: string;
  webDAVRemotePath: string;
  localLibraryPath: string;
}

export interface DriveSyncConfig {
  mode: DriveTransportMode;
  rootFolderName: string;
  sharedFolderURLOrID: string;
  mountPath: string;
  selectedGDirectAccount?: string | null;
  useGDirectIPAcceleration: boolean;
  iCloudFolderName?: string;
  iCloudCustomFolderPath?: string;
  webDAVServerURL: string;
  webDAVUsername: string;
  webDAVRemotePath: string;
  localLibraryPath: string;
  autoSyncIntervalSeconds: number;
  syncThumbnails: boolean;
  syncEmbeddings: boolean;
  backends?: SyncBackendProfile[];
}

export interface DriveAccountInfo {
  email: string;
  displayName?: string | null;
  storageUsedBytes?: number | null;
  storageLimitBytes?: number | null;
  source: string;
}

export type SyncPhase =
  | 'idle'
  | 'scanning'
  | 'merging'
  | { uploading: { completed: number; total: number } }
  | { downloading: { completed: number; total: number } }
  | { error: string };

export interface SyncBackendStatus {
  backendID: string;
  name: string;
  mode: DriveTransportMode;
  isEnabled: boolean;
  isPrimary: boolean;
  locationSummary: string;
  phase: SyncPhase;
  lastSyncedAt?: WireDate | null;
  lastError?: string | null;
  currentDetail?: string | null;
  progressFraction?: number | null;
  account?: DriveAccountInfo | null;
}

export interface SyncStatus {
  phase: SyncPhase;
  lastSyncedAt?: WireDate | null;
  pendingOpCount: number;
  account?: DriveAccountInfo | null;
  activeMode: DriveTransportMode;
  lastError?: string | null;
  currentDetail?: string | null;
  progressFraction?: number | null;
  backendStatuses?: SyncBackendStatus[];
}

export interface BackendTestResultDto {
  ok: boolean;
  message: string;
  account?: DriveAccountInfo | null;
}

export function backendModeLabel(mode: DriveTransportMode): string {
  switch (mode) {
    case 'directAPIWithGDirect':
      return 'Google Drive';
    case 'iCloudDrive':
      return 'iCloud Drive';
    case 'webDAV':
      return 'WebDAV 云盘';
    case 'gdirectMount':
      return 'Google Drive 挂载盘';
    case 'localOnly':
      return '纯本地文件夹';
  }
}

export function createDefaultBackendProfile(
  mode: DriveTransportMode,
  overrides: Partial<SyncBackendProfile> = {},
): SyncBackendProfile {
  const randomId =
    typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function'
      ? crypto.randomUUID().toUpperCase()
      : `${Date.now().toString(16).padStart(8, '0')}-0000-4000-8000-${Math.floor(Math.random() * 1e12)
          .toString(16)
          .padStart(12, '0')}`.toUpperCase();
  return {
    id: randomId,
    name: backendModeLabel(mode),
    mode,
    isEnabled: true,
    isPrimary: false,
    rootFolderName: 'Charkle',
    sharedFolderURLOrID: '',
    mountPath: 'G:\\',
    selectedGDirectAccount: null,
    useGDirectIPAcceleration: true,
    iCloudFolderName: 'Charkle',
    iCloudCustomFolderPath: '',
    iCloudContainerIdentifier: '',
    webDAVServerURL: '',
    webDAVUsername: '',
    webDAVRemotePath: '/Charkle',
    localLibraryPath: '',
    ...overrides,
  };
}

export function resolveBackends(cfg: DriveSyncConfig | null | undefined): SyncBackendProfile[] {
  if (!cfg) return [];
  if (cfg.backends && cfg.backends.length > 0) {
    const list = cfg.backends.map((b) => ({ ...b }));
    if (!list.some((b) => b.isPrimary)) {
      list[0].isPrimary = true;
    }
    return list;
  }
  return [
    {
      id: LEGACY_PRIMARY_BACKEND_ID,
      name: backendModeLabel(cfg.mode),
      mode: cfg.mode,
      isEnabled: true,
      isPrimary: true,
      rootFolderName: cfg.rootFolderName || 'Charkle',
      sharedFolderURLOrID: cfg.sharedFolderURLOrID || '',
      mountPath: cfg.mountPath || 'G:\\',
      selectedGDirectAccount: cfg.selectedGDirectAccount ?? null,
      useGDirectIPAcceleration: cfg.useGDirectIPAcceleration ?? true,
      iCloudFolderName: cfg.iCloudFolderName || 'Charkle',
      iCloudCustomFolderPath: cfg.iCloudCustomFolderPath || '',
      iCloudContainerIdentifier: '',
      webDAVServerURL: cfg.webDAVServerURL || '',
      webDAVUsername: cfg.webDAVUsername || '',
      webDAVRemotePath: cfg.webDAVRemotePath || '/Charkle',
      localLibraryPath: cfg.localLibraryPath || '',
    },
  ];
}

export function enabledBackends(cfg: DriveSyncConfig | null | undefined): SyncBackendProfile[] {
  return resolveBackends(cfg).filter((b) => b.isEnabled);
}

export function enabledCloudBackends(cfg: DriveSyncConfig | null | undefined): SyncBackendProfile[] {
  return enabledBackends(cfg).filter((b) => b.mode !== 'localOnly');
}

export const AUTO_SYNC_INTERVAL_OPTIONS: ReadonlyArray<{ value: number; label: string }> = [
  { value: 120, label: '每 2 分钟' },
  { value: 300, label: '每 5 分钟' },
  { value: 600, label: '每 10 分钟' },
  { value: 1800, label: '每 30 分钟' },
  { value: 0, label: '仅手动' },
];

export function foregroundSyncCooldownMs(autoSyncIntervalSeconds: number): number | null {
  if (autoSyncIntervalSeconds <= 0) return null;
  const secs =
    autoSyncIntervalSeconds <= 180
      ? autoSyncIntervalSeconds
      : Math.min(Math.max(Math.floor(autoSyncIntervalSeconds / 2), 180), 600);
  return secs * 1000;
}

export function synchronizePrimaryFields(cfg: DriveSyncConfig): DriveSyncConfig {
  if (!cfg.backends || cfg.backends.length === 0) {
    return { ...cfg };
  }
  const list = cfg.backends.map((b) => ({ ...b }));
  let primaryIdx = list.findIndex((b) => b.isPrimary && b.isEnabled);
  if (primaryIdx < 0) primaryIdx = list.findIndex((b) => b.isPrimary);
  if (primaryIdx < 0) primaryIdx = 0;
  for (let i = 0; i < list.length; i += 1) {
    list[i].isPrimary = i === primaryIdx;
  }
  const p = list[primaryIdx];
  return {
    ...cfg,
    backends: list,
    mode: p.mode,
    rootFolderName: p.rootFolderName,
    sharedFolderURLOrID: p.sharedFolderURLOrID,
    mountPath: p.mountPath,
    selectedGDirectAccount: p.selectedGDirectAccount ?? null,
    useGDirectIPAcceleration: p.useGDirectIPAcceleration,
    iCloudFolderName: p.iCloudFolderName,
    iCloudCustomFolderPath: p.iCloudCustomFolderPath,
    webDAVServerURL: p.webDAVServerURL,
    webDAVUsername: p.webDAVUsername,
    webDAVRemotePath: p.webDAVRemotePath,
    localLibraryPath: p.localLibraryPath,
  };
}

export function backendLocationSummary(profile: SyncBackendProfile): string {
  switch (profile.mode) {
    case 'localOnly':
      return profile.localLibraryPath.trim() || '默认本机素材库目录';
    case 'iCloudDrive': {
      const custom = (profile.iCloudCustomFolderPath ?? '').trim();
      if (custom) {
        const parts = custom.replace(/[\\/]+$/, '').split(/[\\/]/);
        const leaf = parts[parts.length - 1] || 'Charkle';
        return `iCloud Drive / ${leaf}`;
      }
      const folder = (profile.iCloudFolderName ?? '').trim().replace(/^[/\\]+|[/\\]+$/g, '') || 'Charkle';
      return `iCloud Drive / ${folder}`;
    }
    case 'webDAV': {
      const urlStr = profile.webDAVServerURL.trim();
      let host = urlStr;
      try {
        host = new URL(urlStr).host || urlStr;
      } catch {
        // keep raw host
      }
      const remote = profile.webDAVRemotePath.trim() || '/Charkle';
      return host
        ? `WebDAV (${host}) / ${remote.replace(/^\/+/, '') || 'Charkle'}`
        : '尚未配置 WebDAV 服务器';
    }
    case 'gdirectMount':
      return `${profile.mountPath.trim() || 'G:\\'}/${profile.rootFolderName.trim() || 'Charkle'}`;
    case 'directAPIWithGDirect': {
      const shared = (profile.sharedFolderURLOrID ?? '').trim();
      if (shared) {
        const match =
          shared.match(/\/folders\/([a-zA-Z0-9_-]{10,})/) ??
          shared.match(/[?&]id=([a-zA-Z0-9_-]{10,})/);
        const id = match ? match[1] : shared;
        return `Google Drive 共享目录（${id.slice(0, 10)}…）`;
      }
      return `Google Drive / ${profile.rootFolderName.trim() || 'Charkle'}`;
    }
  }
}

export interface SyncReport {
  uploadedOps: number;
  downloadedOps: number;
  discoveredRemoteAssets: number;
  discoveredAssetIDs: string[];
  updatedBoards: number;
  reconciledRenames: number;
  downloadedThumbnails?: number;
  durationSeconds: number;
  backendStatuses?: SyncBackendStatus[];
  failedBackendNames?: string[];
  isPartialSuccess?: boolean;
}

export interface CacheStats {
  thumbnailBytes: number;
  originalCacheBytes: number;
  pinnedOfflineBytes: number;
  budgetBytes: number;
  cachedOriginalCount: number;
  pinnedAssetCount: number;
  downloadedVideoBytes?: number;
  downloadedVideoCount?: number;
  reclaimableVideoBytes?: number;
  reclaimableVideoCount?: number;
}

export interface DownloadedVideoCacheItem {
  assetId: string;
  title: string;
  platformLabel: string;
  fileName: string;
  fileSizeBytes: number;
  durationSeconds?: number | null;
  pinnedOffline: boolean;
  clipCount: number;
  sourceUrl?: string | null;
}

export interface ReleaseLocalVideoReport {
  releasedAssetIds: string[];
  freedBytes: number;
  skippedPinnedCount: number;
  skippedUnsupportedCount: number;
  cacheStats: CacheStats;
}

export type BackdropKind = 'mica' | 'solidFallback';

export type AccentSource = 'studio' | 'windows';

export type WorkspaceTintSource = 'backdrop' | 'neutral';

export interface WindowSurfaceState {
  buildNumber: number;
  backdrop: BackdropKind;
  isDark: boolean;
  transparencyEnabled: boolean;
  animationsEnabled: boolean;
  snapLayoutsSupported: boolean;
  systemAccentHex?: string | null;
  desktopBackdropHex?: string | null;
}

export interface ClientRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

export type DragOutOutcome = 'copied' | 'moved' | 'linked' | 'cancelled';

export type ShelfTargetMode = 'inbox' | 'folder' | 'activeMoodboard';

export interface HotkeyConfig {
  enabled: boolean;
  captureArea: string;
  toggleShelf: string;
  collectClipboard: string;
}

export interface MonitorCaptureInfo {
  index: number;
  left: number;
  top: number;
  width: number;
  height: number;
  dpiX: number;
  dpiY: number;
  scaleFactor: number;
  isPrimary: boolean;
}

export interface VirtualDesktopBounds {
  left: number;
  top: number;
  width: number;
  height: number;
}

export interface CaptureSessionInfo {
  token: string;
  bounds: VirtualDesktopBounds;
  monitors: MonitorCaptureInfo[];
  width: number;
  height: number;
  targetFolderId?: string | null;
  targetBoardId?: string | null;
}

export interface ClipboardPreview {
  kind: 'image' | 'files' | 'url' | 'color' | 'text' | string;
  label: string;
  url?: string | null;
  hex?: string | null;
  fileCount: number;
  isSocialOrGithubUrl: boolean;
}

export interface OcrDiagnostics {
  availableLanguages: string[];
  selectedLanguage?: string | null;
  hasChinese: boolean;
  hasEnglish: boolean;
  diagnosticMessage?: string | null;
}

export interface DesktopIntegrationStatus {
  hotkeys: HotkeyConfig;
  autostartEnabled: boolean;
  trayActive: boolean;
  deepLinkScheme: string;
  ocr: OcrDiagnostics;
  gdirectPath?: string | null;
  shelfVisible: boolean;
  shelfPinned: boolean;
}

export type DeepLinkPayload =
  | { action: 'openAsset'; id: string }
  | { action: 'openFolder'; id: string }
  | { action: 'openBoard'; id: string }
  | { action: 'captureArea' }
  | { action: 'toggleShelf' };

export type SidebarDestination =
  | { type: 'allItems' }
  | { type: 'inbox' }
  | { type: 'moodboardsHome' }
  | { type: 'moodboard'; id: string }
  | { type: 'pinterest' }
  | { type: 'untagged' }
  | { type: 'recent' }
  | { type: 'trash' }
  | { type: 'folder'; id: string }
  | { type: 'smartFolder'; id: string }
  | { type: 'tag'; name: string };

export interface FolderTreeNode {
  folder: FolderRecord;
  depth: number;
  children: FolderTreeNode[];
  totalAssetCount: number;
}

export function buildFolderTree(folders: FolderRecord[]): FolderTreeNode[] {
  const byParent = new Map<string | null, FolderRecord[]>();
  const idSet = new Set(folders.map((f) => f.id));

  for (const f of folders) {
    const pid = f.parentID && idSet.has(f.parentID) ? f.parentID : null;
    const list = byParent.get(pid) ?? [];
    list.push(f);
    byParent.set(pid, list);
  }

  for (const list of byParent.values()) {
    list.sort((a, b) => a.sortOrder - b.sortOrder || a.name.localeCompare(b.name));
  }

  const visited = new Set<string>();
  const walk = (parentId: string | null, depth: number): FolderTreeNode[] => {
    const items = byParent.get(parentId) ?? [];
    const out: FolderTreeNode[] = [];
    for (const folder of items) {
      if (visited.has(folder.id)) continue;
      visited.add(folder.id);
      const children = walk(folder.id, depth + 1);
      const childSum = children.reduce((acc, c) => acc + c.totalAssetCount, 0);
      out.push({
        folder,
        depth,
        children,
        totalAssetCount: folder.assetCount + childSum,
      });
    }
    return out;
  };

  return walk(null, 0);
}

export function flattenFolderTree(nodes: FolderTreeNode[]): FolderTreeNode[] {
  const result: FolderTreeNode[] = [];
  const visit = (list: FolderTreeNode[]) => {
    for (const n of list) {
      result.push(n);
      visit(n.children);
    }
  };
  visit(nodes);
  return result;
}

export function isPdfDocument(asset: Pick<AssetRecord, 'fileName' | 'mimeType'>): boolean {
  return asset.mimeType === 'application/pdf' || /\.pdf$/i.test(asset.fileName);
}

export function documentFormatLabel(asset: Pick<AssetRecord, 'fileName' | 'mimeType'>): string {
  if (isPdfDocument(asset)) return 'PDF';
  return asset.fileName.match(/\.([a-z0-9]{1,12})$/i)?.[1].toUpperCase() ?? '';
}

export function hasAssetPixelDimensions(
  asset: Pick<AssetRecord, 'mediaKind' | 'pixelWidth' | 'pixelHeight'>,
): boolean {
  return asset.mediaKind !== 'document' && asset.pixelWidth > 0 && asset.pixelHeight > 0;
}

export function mediaKindLabel(kind: MediaKind): string {
  switch (kind) {
    case 'image':
      return '图片';
    case 'animatedImage':
      return '动图';
    case 'video':
      return '视频';
    case 'audio':
      return '音频';
    case 'document':
      return '文档';
    case 'webBookmark':
      return '网页';
    case 'designFile':
      return '设计稿';
    case 'model3D':
      return '3D 模型';
  }
}

export function matchesSmartFolderRule(asset: AssetRecord, rule: SmartFolderRule): boolean {
  if (asset.isTrashed) return false;
  const checks: boolean[] = [];

  const cleanTags = rule.tags.map((t) => t.trim().toLowerCase()).filter(Boolean);
  if (cleanTags.length > 0) {
    const assetTags = new Set(asset.tags.map((t) => t.trim().toLowerCase()));
    checks.push(
      rule.matchMode === 'all'
        ? cleanTags.every((t) => assetTags.has(t))
        : cleanTags.some((t) => assetTags.has(t)),
    );
  }

  const q = rule.descriptionQuery.trim().toLowerCase();
  if (q) {
    const hay = [
      asset.title,
      asset.notes,
      asset.aiDescription ?? '',
      asset.ocrText ?? '',
      asset.richMetadata?.githubRepo?.fullName ?? '',
      asset.richMetadata?.githubRepo?.description ?? '',
      asset.richMetadata?.socialPost?.bodyText ?? '',
      ...(asset.richMetadata?.videoClipAnnotations ?? []).map((c) => `${c.title ?? ''} ${c.note}`),
    ]
      .join('\n')
      .toLowerCase();
    const tokens = q.split(/\s+/).filter(Boolean);
    checks.push(tokens.every((tok) => hay.includes(tok)));
  }

  const cleanColors = rule.colorHexes.map((c) => c.trim().toLowerCase()).filter(Boolean);
  if (cleanColors.length > 0) {
    checks.push(
      asset.dominantColors.some((c) =>
        cleanColors.some((target) => hexDistanceApprox(c.hex, target) <= Math.max(24, rule.colorTolerance * 2.5)),
      ),
    );
  }

  if (rule.mediaKinds.length > 0) {
    checks.push(rule.mediaKinds.includes(asset.mediaKind));
  }
  if (rule.minRating > 0) {
    checks.push(asset.rating >= rule.minRating);
  }

  if (checks.length === 0) return false;
  return rule.matchMode === 'all' ? checks.every(Boolean) : checks.some(Boolean);
}

function hexDistanceApprox(hexA: string, hexB: string): number {
  const a = hexA.replace('#', '');
  const b = hexB.replace('#', '');
  if (a.length !== 6 || b.length !== 6) return 999;
  const dr = parseInt(a.slice(0, 2), 16) - parseInt(b.slice(0, 2), 16);
  const dg = parseInt(a.slice(2, 4), 16) - parseInt(b.slice(2, 4), 16);
  const db = parseInt(a.slice(4, 6), 16) - parseInt(b.slice(4, 6), 16);
  return Math.sqrt(dr * dr + dg * dg + db * db);
}

// =========================================================================
// M5 Hybrid Cloud AI, Usage Telemetry, TypeSafe Jev, External Agent & Settings
// =========================================================================

export type SettingsTabId =
  | 'general'
  | 'library'
  | 'sync'
  | 'dropShelf'
  | 'captureShortcuts'
  | 'ai'
  | 'externalAgents'
  | 'extensions'
  | 'advancedAbout';

export type CloudAIProviderKind =
  | 'disabled'
  | 'chatGPTSubscription'
  | 'gemini'
  | 'openAICompatible';

export type CustomAIEndpointFormat =
  | 'openAIChatCompletions'
  | 'anthropicMessages'
  | 'openAIResponses';

export interface AIProviderConfig {
  provider: CloudAIProviderKind;
  customEndpointFormat: CustomAIEndpointFormat;
  baseURL: string;
  chatModel: string;
  embeddingModel: string;
  autoAnalyzeOnImport: boolean;
  sendThumbnailsToCloud: boolean;
}

export interface ChatGPTAccountSession {
  status: 'disconnected' | 'connected' | 'reauthRequired';
  sharingEnabled: boolean;
  email?: string | null;
  name?: string | null;
  subject?: string | null;
  lastUpdatedAt?: WireDate | null;
}

export type CloudAIUsageCategory = 'standard' | 'jev';

export interface CloudAIUsageBucket {
  dayKey: string;
  todayRequests: number;
  todayInputTokens: number;
  todayOutputTokens: number;
  todayTotalTokens: number;
  totalRequests: number;
  totalInputTokens: number;
  totalOutputTokens: number;
  totalTokens: number;
  lastProviderLabel?: string | null;
  lastModel?: string | null;
  lastUsedAt?: WireDate | null;
  lastCallTokens: number;
}

export interface CloudAIUsageSummary {
  dayKey: string;
  todayRequests: number;
  todayInputTokens: number;
  todayOutputTokens: number;
  todayTotalTokens: number;
  totalRequests: number;
  totalInputTokens: number;
  totalOutputTokens: number;
  totalTokens: number;
  lastProviderLabel?: string | null;
  lastModel?: string | null;
  lastUsedAt?: WireDate | null;
  lastCallTokens: number;
  standard: CloudAIUsageBucket;
  jev: CloudAIUsageBucket;
}

export interface AIProviderStateDto {
  config: AIProviderConfig;
  hasApiKey: boolean;
  chatgptSession: ChatGPTAccountSession;
  usage: CloudAIUsageSummary;
}

export interface AIConnectionTestResult {
  ok: boolean;
  providerLabel: string;
  model: string;
  message: string;
  latencyMs: number;
}

export interface TypeSafeExperimentalConfig {
  enabled: boolean;
  baseURL: string;
  model: string;
  minConfidence: number;
  lowConfidencePadding: number;
  minPresenceProbability: number;
  enableMoodboardFocusCrop: boolean;
  enableAutoCleanCrop: boolean;
  enableSubjectPalette: boolean;
  enablePinpointAnnotations: boolean;
  enableSemanticSearch: boolean;
  enableInboxSmartTriage: boolean;
  enableCuratorVisualRerank: boolean;
  enableClosedSetTagging: boolean;
  autoApplyHighConfidenceTags: boolean;
  highConfidenceTagThreshold: number;
  suggestedTagThreshold: number;
}

export interface TypeSafeModelInfo {
  name: string;
  description: string;
  release_date: string;
}

export interface TypeSafeStateDto {
  config: TypeSafeExperimentalConfig;
  hasApiKey: boolean;
}

export interface TypeSafeTestResultDto {
  ok: boolean;
  message: string;
  models: TypeSafeModelInfo[];
}

export interface InboxTriageRecommendation {
  assetID: string;
  assetTitle: string;
  recommendedFolderID?: string | null;
  recommendedFolderName?: string | null;
  confidence: number;
  fitProbability: number;
  reason: string;
  source: 'typeSafeJev' | 'appleVisionSaliency';
}

export type ExternalAgentAccessLevel =
  | 'readOnly'
  | 'inboxAndEnrich'
  | 'readWriteOrganize';

export interface ExternalAgentToken {
  id: string;
  name: string;
  tokenPrefix: string;
  tokenHash: string;
  accessLevel: ExternalAgentAccessLevel;
  isEnabled: boolean;
  createdAt: string;
}

export interface ExternalAgentConfig {
  enabled?: boolean;
  mcpEnabled: boolean;
  httpMCPEnabled: boolean;
  allowRemoteHTTPMCP: boolean;
  accessLevel: ExternalAgentAccessLevel;
  tokens: ExternalAgentToken[];
}

export interface ExternalAgentStateDto {
  config: ExternalAgentConfig;
  cliBinaryPath: string;
  libraryDir: string;
  mcpConfigJson: string;
  httpMcpEndpointUrl: string;
  httpMcpRunning: boolean;
  httpMcpConfigJson: string;
  readToolCount: number;
  writeToolCount: number;
  resourceCount: number;
}

export interface MintExternalAgentTokenDto {
  state: ExternalAgentStateDto;
  token: ExternalAgentToken;
  plaintext: string;
}

export interface StorageMigrationReport {
  sourceMode: DriveTransportMode;
  targetMode: DriveTransportMode;
  targetLocation: string;
  downloadedOriginals: number;
  migratedAssets: number;
  migratedFolders: number;
  migratedBoards: number;
  durationSeconds: number;
}

export interface GDirectEnvironmentSnapshot {
  cliPath?: string | null;
  cliVersion?: string | null;
  appVersion?: string | null;
  hasVersionMismatch: boolean;
  rclonePath?: string | null;
  accounts: string[];
  defaultAccount?: string | null;
  endpoints: Array<{ ip: string; latencyMs: number; healthy: boolean }>;
  mountPath: string;
  isMountActive: boolean;
  bypassTunEnabled: boolean;
}

export interface GDirectInstallProgress {
  phase: 'checking' | 'downloading' | 'verifying' | 'done' | string;
  message: string;
  downloadedBytes: number;
  totalBytes: number;
  fraction: number;
}

export interface GDirectInstallResult {
  tagName: string;
  version: string;
  cliPath: string;
  assetName: string;
  verifiedSha256: string;
  sizeBytes: number;
}

/**
 * Allowlist check: returns true only when `account` represents an actual Google Drive Direct API
 * OAuth account (never a local directory path, mounted drive, WebDAV, or gdirect fallback).
 */
export function isDirectGoogleDriveAccount(
  account?: DriveAccountInfo | null,
): account is DriveAccountInfo {
  if (!account) return false;
  const email = (account.email ?? '').trim();
  if (!email || !email.includes('@')) return false;
  if (/^[a-z]:[\\/]/i.test(email) || email.startsWith('\\\\') || email.startsWith('/')) {
    return false;
  }
  const source = (account.source ?? '').trim().toLowerCase();
  if (
    source === 'webdav' ||
    source === 'icloud drive' ||
    source === 'icloud' ||
    source === 'local folder' ||
    source === '本地文件夹' ||
    source === 'mounted drive' ||
    source === 'gdirect' ||
    source === 'gdirect mount'
  ) {
    return false;
  }
  return (
    source.includes('google') ||
    source === 'in-memory drive' ||
    source === 'directapi' ||
    source === 'direct api'
  );
}

export interface SystemDiagnosticsDto {
  appVersion: string;
  schemaVersion: number;
  dataDir: string;
  databasePath: string;
  gdirect: GDirectEnvironmentSnapshot;
  ocr: OcrDiagnostics;
}

export interface SyncAuthStateDto {
  hasGoogleOAuthClient: boolean;
  hasWebdavPassword: boolean;
}

export interface WebdavTestResultDto {
  ok: boolean;
  message: string;
}

export interface ExternalAgentSelfCheckDto {
  ok: boolean;
  summary: string;
}

export interface RebuildIndexResultDto {
  processed: number;
  total: number;
}

export type ShelfDockEdge = 'top' | 'left' | 'right';

export type ShelfPresentationMode =
  | 'alwaysShowRecent'
  | 'dropOnlyOnDrag'
  | 'alwaysDropOnlyUntilExpanded';

export type ShelfExpandTrigger = 'drag' | 'hover' | 'manual' | 'statusBanner';

export function normalizeShelfPresentationMode(
  raw?: string | null,
): ShelfPresentationMode {
  if (raw === 'dropOnlyOnDrag' || raw === 'alwaysDropOnlyUntilExpanded') {
    return raw;
  }
  return 'alwaysShowRecent';
}

export function shouldShowRecentStripOnExpand(
  mode: ShelfPresentationMode,
  trigger: ShelfExpandTrigger,
): boolean {
  switch (mode) {
    case 'alwaysShowRecent':
      return true;
    case 'dropOnlyOnDrag':
      return trigger === 'hover' || trigger === 'manual';
    case 'alwaysDropOnlyUntilExpanded':
      return false;
  }
}

export function shelfPresentationModeSubtitle(mode: ShelfPresentationMode): string {
  switch (mode) {
    case 'alwaysShowRecent':
      return '展开时始终显示收集区与最近素材';
    case 'dropOnlyOnDrag':
      return '拖放靠近边缘时仅展精简收集窗，悬停或快捷键打开时显示最近素材';
    case 'alwaysDropOnlyUntilExpanded':
      return '始终先展开精简收集窗，点击「展开最近素材」后再展开列表';
  }
}

export interface ShelfSettings {
  enabled: boolean;
  hoverTriggerEnabled: boolean;
  defaultTargetMode: ShelfTargetMode;
  defaultFolderId?: string | null;
  minimalMode?: boolean;
  dockEdge?: ShelfDockEdge;
  presentationMode?: ShelfPresentationMode;
}

export interface ExtensionBridgeStateDto {
  enabled: boolean;
  running: boolean;
  port: number;
  baseUrl: string;
  allowLocalAutoPair: boolean;
  accessToken: string;
  lastError?: string | null;
  bundledExtensionDir?: string | null;
  bundledExtensionManifestPath?: string | null;
}

// =========================================================================
// Native GitHub Releases In-App Updater
// =========================================================================

export interface AppReleaseUpdate {
  tagName: string;
  version: string;
  title: string;
  releaseNotes: string;
  htmlUrl: string;
  publishedAt?: string | null;
  assetName: string;
  downloadUrl: string;
  assetSizeBytes: number;
  expectedSha256?: string | null;
}

export type UpdateCheckOutcome =
  | { kind: 'upToDate'; latestVersion: string }
  | { kind: 'updateAvailable'; update: AppReleaseUpdate };

export interface UpdatePreferencesDto {
  currentVersion: string;
  autoCheckUpdates: boolean;
  lastUpdateCheckAtMs?: number | null;
  skippedVersion?: string | null;
  releasesPageUrl: string;
}

export interface UpdateCheckResponseDto {
  currentVersion: string;
  outcome: UpdateCheckOutcome;
  checkedAtMs: number;
  shouldNotify: boolean;
  preferences: UpdatePreferencesDto;
}

export interface UpdateDownloadProgress {
  tagName: string;
  downloadedBytes: number;
  totalBytes: number;
  fraction: number;
}

export interface VerifiedUpdateInstaller {
  tagName: string;
  version: string;
  installerPath: string;
  fileName: string;
  verifiedSha256: string;
  sizeBytes: number;
  checksumVerifiedAgainstRelease: boolean;
}

export type AppUpdateState =
  | { status: 'idle' }
  | { status: 'checking' }
  | { status: 'upToDate'; checkedAtMs: number; latestVersion: string }
  | { status: 'available'; update: AppReleaseUpdate }
  | { status: 'downloading'; update: AppReleaseUpdate; progress: UpdateDownloadProgress }
  | { status: 'verifying'; update: AppReleaseUpdate }
  | { status: 'readyToInstall'; update: AppReleaseUpdate; installer: VerifiedUpdateInstaller }
  | { status: 'installing'; update: AppReleaseUpdate; installer: VerifiedUpdateInstaller }
  | {
      status: 'manualInstallRequired';
      update: AppReleaseUpdate;
      installer: VerifiedUpdateInstaller;
      reason: string;
    }
  | { status: 'failed'; message: string; update?: AppReleaseUpdate | null };

// =========================================================================
// Material Package Importer (.eaglepack / .library) & Classical Smart Dedup
// =========================================================================

export interface MaterialPackageImportResult {
  packageName: string;
  importedAssetCount: number;
  createdFolderCount: number;
  rootFolderID: string | null;
  skippedDeletedCount: number;
  skippedMissingCount: number;
}

export type DeduplicationSensitivity = 'strict' | 'balanced' | 'relaxed';

export type DuplicateMatchKind =
  | 'exactBinary'
  | 'nearIdentical'
  | 'canonicalLink'
  | 'normalizedText'
  | 'audioWaveform';

export type DuplicateDisposalMode = 'moveToTrash' | 'permanentlyDelete';

export type DeduplicationScanScope =
  | { type: 'allActive' }
  | { type: 'inbox' }
  | { type: 'folder'; folderID: string; includeSubfolders: boolean };

export interface DuplicateAssetCandidate {
  asset: AssetRecord;
  qualityScore: number;
  resolutionPixels: number;
  formatLabel: string;
  isLosslessFormat: boolean;
  sharpnessScore: number;
  isRecommendedKeep: boolean;
  isReferencedByBoard: boolean;
  similarityToKeeper: number;
  qualityReasons: string[];
}

export interface DuplicateGroup {
  id: string;
  primaryMediaKind: MediaKind;
  matchKind: DuplicateMatchKind;
  similarityScore: number;
  recommendedKeepAssetID: string;
  candidates: DuplicateAssetCandidate[];
  reclaimableBytes: number;
}

export interface DeduplicationScanReport {
  scannedAssetCount: number;
  skippedNonVisualCount: number;
  groups: DuplicateGroup[];
  totalDuplicateItems: number;
  totalReclaimableBytes: number;
  durationSeconds: number;
}

export interface DeduplicationResolutionPlan {
  keepAssetID: string;
  removeAssetIDs: string[];
}

export interface DeduplicationCleanupResult {
  resolvedGroupCount: number;
  removedAssetCount: number;
  reclaimedBytes: number;
  mergedMetadataCount: number;
  updatedBoardCount: number;
}

// MARK: - Pinterest v1.4.1 Contracts

export interface PinterestAccount {
  id: string;
  username: string;
  fullName: string;
  avatarURL?: string | null;
  email?: string | null;
}

export interface PinterestBoard {
  id: string;
  name: string;
  urlPath: string;
  description?: string | null;
  pinCount: number;
  coverImageURL?: string | null;
  isSecret: boolean;
  ownerUsername?: string | null;
}

export interface PinterestPin {
  id: string;
  title: string;
  description: string;
  authorName?: string | null;
  authorUsername?: string | null;
  authorAvatarURL?: string | null;
  boardName?: string | null;
  boardID?: string | null;
  domain?: string | null;
  linkURL?: string | null;
  pinPageURL: string;
  originalURL?: string | null;
  previewURL?: string | null;
  thumbnailURL?: string | null;
  videoURL?: string | null;
  pixelWidth: number;
  pixelHeight: number;
  dominantColorHex?: string | null;
}

export type PinterestFeedSource =
  | { kind: 'home' }
  | { kind: 'search'; query: string }
  | { kind: 'board'; board: PinterestBoard }
  | { kind: 'similar'; seedPin: PinterestPin };

export interface PinterestFeedPage {
  pins: PinterestPin[];
  nextBookmark?: string | null;
  hasMore: boolean;
  sourceDescription: string;
}

export interface PinterestPinDetailResult {
  pin: PinterestPin;
  similarPins: PinterestPin[];
  nextSimilarBookmark?: string | null;
  hasMoreSimilar: boolean;
}

export interface PinterestBatchImportReport {
  importedAssets: AssetRecord[];
  skippedDuplicatePinIDs: string[];
  failedPinIDs: string[];
  errors: string[];
}

export type PinterestBoardImportDestination =
  | { kind: 'pinterestRootFolder' }
  | { kind: 'libraryRoot' }
  | { kind: 'existingFolder'; folderID: string };

export interface PinterestBoardImportProgress {
  totalBoards: number;
  completedBoards: number;
  currentBoardName: string;
  currentBoardIndex: number;
  currentBoardPinCount: number;
  currentBoardProcessedPins: number;
  importedCount: number;
  skippedCount: number;
  failedCount: number;
  phaseMessage: string;
}

export interface PinterestBoardsImportReport {
  createdOrReusedFolderIDs: string[];
  importedAssetCount: number;
  skippedDuplicateCount: number;
  failedPinCount: number;
  errors: string[];
  wasCancelled: boolean;
}

export interface PinterestTrayImportProgress {
  completed: number;
  total: number;
  currentTitle: string;
}

// MARK: - v1.5.1 Zero-Download Video Streaming Playback Contracts

export interface VideoDirectStream {
  url: string;
  httpHeaders: Record<string, string>;
  isHls: boolean;
  id?: string | null;
  label?: string | null;
  height?: number | null;
  width?: number | null;
  fps?: number | null;
  codec?: string | null;
  bitrate?: number | null;
  badge?: string | null;
  streamInfo?: VideoTechnicalMetadata | null;
}

export interface VideoDashVideoTrack {
  id: string;
  label: string;
  height: number;
  width?: number | null;
  fps?: number | null;
  bandwidth: number;
  mimeType: string;
  codecs: string;
  codecLabel?: string | null;
  baseUrl: string;
  backupUrls?: string[];
  initRange: string;
  indexRange: string;
  frameRate?: string | null;
  sar?: string | null;
  badge?: string | null;
  bilibiliQn?: number | null;
}

export interface VideoDashAudioTrack {
  id: string;
  bandwidth: number;
  mimeType: string;
  codecs: string;
  baseUrl: string;
  backupUrls?: string[];
  initRange: string;
  indexRange: string;
}

export interface VideoDashManifest {
  durationMs: number;
  minBufferTimeMs?: number;
  httpHeaders: Record<string, string>;
  videoTracks: VideoDashVideoTrack[];
  audioTracks: VideoDashAudioTrack[];
}

export interface VideoLockedQualityOption {
  id: string;
  label: string;
  height: number;
  fps?: number | null;
  badge?: string | null;
  requiresLogin: boolean;
  requiresVip: boolean;
  bilibiliQn?: number | null;
}

export interface VideoEmbedPlayer {
  url: string;
  referer: string;
  userAgent?: string | null;
  useIframeWrapper: boolean;
  embedHtml: string;
}

export interface VideoStreamPlaybackPlan {
  directStreams: VideoDirectStream[];
  dashManifest?: VideoDashManifest | null;
  lockedQualities?: VideoLockedQualityOption[];
  platform?: VideoAuthPlatform | null;
  account?: VideoPlatformAccountStatus | null;
  embedPlayer?: VideoEmbedPlayer | null;
  watchUrl?: string | null;
  videoMetadata?: VideoTechnicalMetadata | null;
}

export type VideoStreamQualityPreference =
  | 'auto'
  | 'highest'
  | '2160'
  | '1440'
  | '1080'
  | '720'
  | '480'
  | '360';

const PREFERRED_STREAM_QUALITY_KEY = 'charkle.video.preferredStreamQuality';

export function loadPreferredStreamQuality(): VideoStreamQualityPreference {
  if (typeof window === 'undefined') return 'auto';
  try {
    const raw = window.localStorage.getItem(PREFERRED_STREAM_QUALITY_KEY);
    if (
      raw === 'auto' ||
      raw === 'highest' ||
      raw === '2160' ||
      raw === '1440' ||
      raw === '1080' ||
      raw === '720' ||
      raw === '480' ||
      raw === '360'
    ) {
      return raw;
    }
  } catch {
    // Ignore storage access failures
  }
  return 'auto';
}

export function savePreferredStreamQuality(pref: VideoStreamQualityPreference): void {
  if (typeof window === 'undefined') return;
  try {
    window.localStorage.setItem(PREFERRED_STREAM_QUALITY_KEY, pref);
  } catch {
    // Ignore storage write failures
  }
}

/** Merges multiple `VideoTechnicalMetadata` sources in priority order (earliest non-empty field wins). */
export function mergeVideoTechnicalMetadata(
  ...sources: Array<VideoTechnicalMetadata | null | undefined>
): VideoTechnicalMetadata {
  const out: VideoTechnicalMetadata = {};
  const cleanStr = (v: string | null | undefined): string | null => {
    if (typeof v !== 'string') return null;
    const t = v.trim();
    return t.length > 0 ? t : null;
  };
  const cleanPos = (v: number | null | undefined): number | null =>
    typeof v === 'number' && Number.isFinite(v) && v > 0 ? v : null;

  for (const src of sources) {
    if (!src) continue;
    if (!out.containerFormat) out.containerFormat = cleanStr(src.containerFormat);
    if (!out.mimeType) out.mimeType = cleanStr(src.mimeType);
    if ((!out.width || !out.height) && cleanPos(src.width) && cleanPos(src.height)) {
      out.width = Math.round(src.width!);
      out.height = Math.round(src.height!);
    }
    if (!out.durationSeconds) out.durationSeconds = cleanPos(src.durationSeconds);
    if (!out.fileSizeBytes) out.fileSizeBytes = cleanPos(src.fileSizeBytes);
    if (!out.overallBitrateBps) out.overallBitrateBps = cleanPos(src.overallBitrateBps);
    if (!out.videoCodec) out.videoCodec = cleanStr(src.videoCodec);
    if (!out.videoProfile) out.videoProfile = cleanStr(src.videoProfile);
    if (!out.videoBitrateBps) out.videoBitrateBps = cleanPos(src.videoBitrateBps);
    if (!out.frameRate) {
      const fps = cleanPos(src.frameRate);
      if (fps && fps <= 1000) out.frameRate = fps;
    }
    if (!out.bitDepth) {
      const bd = cleanPos(src.bitDepth);
      if (bd && bd <= 32) out.bitDepth = Math.round(bd);
    }
    if (!out.colorSpace) out.colorSpace = cleanStr(src.colorSpace);
    if (!out.audioCodec) out.audioCodec = cleanStr(src.audioCodec);
    if (!out.audioBitrateBps) out.audioBitrateBps = cleanPos(src.audioBitrateBps);
    if (!out.audioSampleRate) out.audioSampleRate = cleanPos(src.audioSampleRate);
    if (!out.audioChannels) out.audioChannels = cleanPos(src.audioChannels);
    if (!out.qualityLabel) out.qualityLabel = cleanStr(src.qualityLabel);
  }

  if (!out.overallBitrateBps && out.fileSizeBytes && out.durationSeconds && out.durationSeconds > 0.2) {
    const derived = Math.round((out.fileSizeBytes * 8) / out.durationSeconds);
    if (Number.isFinite(derived) && derived >= 1000) {
      out.overallBitrateBps = derived;
    }
  }
  return out;
}

/** True when `asset` represents a video file, downloaded video bookmark, or online video bookmark. */
export function isVideoAsset(asset: AssetRecord | null | undefined): boolean {
  if (!asset) return false;
  if (asset.mediaKind === 'video') return true;
  if (hasAttachedVideoFile(asset)) return true;
  const post = asset.richMetadata?.socialPost;
  if (post && (isZeroDownloadVideoBookmark(post) || Boolean(post.hasVideo))) return true;
  const web = asset.richMetadata?.webPage;
  if (web && (Boolean(web.hasVideo) || Boolean(web.attachments?.some((a) => a.kind === 'video')))) {
    return true;
  }
  return asset.mediaKind === 'webBookmark' && isStreamableVideoUrl(asset.sourceURL);
}

/** Formats a bitrate in bits/sec into a crisp human-readable string (e.g. `1.45 Mbps`, `860 kbps`). */
export function formatBitrateBps(bps: number | null | undefined): string | null {
  if (typeof bps !== 'number' || !Number.isFinite(bps) || bps <= 0) return null;
  if (bps >= 1_000_000) {
    const mbps = bps / 1_000_000;
    return `${mbps >= 100 ? mbps.toFixed(0) : mbps >= 10 ? mbps.toFixed(1) : mbps.toFixed(2)} Mbps`;
  }
  const kbps = Math.round(bps / 1_000);
  if (kbps <= 0) return null;
  return `${kbps} kbps`;
}

/** Formats a video frame rate cleanly (`24 fps`, `23.98 fps`, `29.97 fps`, `30 fps`, `59.94 fps`, `60 fps`). */
export function formatFrameRate(fps: number | null | undefined): string | null {
  if (typeof fps !== 'number' || !Number.isFinite(fps) || fps <= 0 || fps > 1000) return null;
  const nearestInt = Math.round(fps);
  if (Math.abs(fps - nearestInt) < 0.01) {
    return `${nearestInt} fps`;
  }
  return `${Number(fps.toFixed(2))} fps`;
}

/** Formats audio technical metadata into a compact spec line (e.g. `AAC · 128 kbps · 48 kHz · 立体声`). */
export function formatAudioSpecSummary(meta: VideoTechnicalMetadata | null | undefined): string | null {
  if (!meta) return null;
  const parts: string[] = [];
  if (meta.audioCodec?.trim()) {
    parts.push(meta.audioCodec.trim());
  }
  const bitrate = formatBitrateBps(meta.audioBitrateBps);
  if (bitrate) {
    parts.push(bitrate);
  }
  if (typeof meta.audioSampleRate === 'number' && Number.isFinite(meta.audioSampleRate) && meta.audioSampleRate > 0) {
    const khz = meta.audioSampleRate / 1000;
    parts.push(`${Number.isInteger(khz) ? khz : Number(khz.toFixed(1))} kHz`);
  }
  if (typeof meta.audioChannels === 'number' && Number.isFinite(meta.audioChannels) && meta.audioChannels > 0) {
    const ch = Math.round(meta.audioChannels);
    if (ch === 1) parts.push('单声道');
    else if (ch === 2) parts.push('立体声');
    else if (ch === 6) parts.push('5.1 声道');
    else if (ch === 8) parts.push('7.1 声道');
    else parts.push(`${ch} 声道`);
  }
  return parts.length > 0 ? parts.join(' · ') : null;
}

/** Returns standard resolution tier badge (`4K`, `2K`, `1080P`, `720P`, `480P`, `360P`) from short edge. */
export function formatVideoResolutionTier(width?: number | null, height?: number | null): string | null {
  if (!width || !height || width <= 0 || height <= 0) return null;
  const shortEdge = Math.min(width, height);
  const longEdge = Math.max(width, height);
  if (shortEdge >= 4000 || longEdge >= 7200) return '8K';
  if (shortEdge >= 2000 || longEdge >= 3600) return '4K';
  if (shortEdge >= 1350 || longEdge >= 2400) return '2K';
  if (shortEdge >= 1000) return '1080P';
  if (shortEdge >= 680) return '720P';
  if (shortEdge >= 450) return '480P';
  if (shortEdge >= 320) return '360P';
  return `${Math.round(shortEdge)}P`;
}

/** Formats video orientation & common aspect ratio cleanly (e.g. `16:9 横屏`, `9:16 竖屏`, `1:1 方形`). */
export function formatVideoAspectLabel(width: number, height: number): string {
  if (width <= 0 || height <= 0) return '视频';
  const ratio = width / height;
  const knownRatios: Array<[number, string]> = [
    [16 / 9, '16:9'],
    [9 / 16, '9:16'],
    [4 / 3, '4:3'],
    [3 / 4, '3:4'],
    [21 / 9, '21:9'],
    [1, '1:1'],
    [2.39, '2.39:1'],
    [2.35, '2.35:1'],
  ];
  let matchedRatio: string | null = null;
  for (const [target, label] of knownRatios) {
    if (Math.abs(ratio - target) / target <= 0.03) {
      matchedRatio = label;
      break;
    }
  }
  const orient =
    ratio >= 2.0 ? '超宽屏' : ratio > 1.08 ? '横屏' : ratio < 0.92 ? '竖屏' : '方形';
  return matchedRatio ? `${matchedRatio} ${orient}` : orient;
}

/** True when `meta` already contains rich video stream details (codec, bitrate, or frame rate). */
export function hasDetailedVideoSpecs(meta: VideoTechnicalMetadata | null | undefined): boolean {
  if (!meta) return false;
  return Boolean(
    meta.videoCodec?.trim() ||
      (meta.videoBitrateBps && meta.videoBitrateBps > 0) ||
      (meta.overallBitrateBps && meta.overallBitrateBps > 0) ||
      (meta.frameRate && meta.frameRate > 0),
  );
}

/** Formats video codec + optional profile + 10-bit/12-bit indicator (e.g. `HEVC (Main 10) · 10-bit`). */
export function formatVideoCodecSummary(meta: VideoTechnicalMetadata | null | undefined): string | null {
  if (!meta?.videoCodec?.trim()) return null;
  let text = meta.videoCodec.trim();
  const profile = meta.videoProfile?.trim();
  if (profile && !text.toLowerCase().includes(profile.toLowerCase())) {
    text = `${text} (${profile})`;
  }
  if (typeof meta.bitDepth === 'number' && meta.bitDepth >= 10) {
    text = `${text} · ${Math.round(meta.bitDepth)}-bit`;
  }
  return text;
}

/** Infers container format (`MP4`, `MOV`, `WebM`, `MKV`, `AVI`, `HLS`, `FLV`) from filename, MIME, or URL. */
export function inferVideoContainerFromNameOrUrl(
  fileName?: string | null,
  mimeType?: string | null,
  url?: string | null,
): string | null {
  const mime = (mimeType ?? '').toLowerCase();
  if (mime.includes('mpegurl')) return 'HLS';
  if (mime.includes('video/mp4') || mime.includes('m4v')) return 'MP4';
  if (mime.includes('video/webm')) return 'WebM';
  if (mime.includes('video/quicktime')) return 'MOV';
  if (mime.includes('matroska')) return 'MKV';
  if (mime.includes('x-msvideo') || mime.includes('video/avi')) return 'AVI';
  if (mime.includes('flv')) return 'FLV';

  const checkPath = (raw?: string | null): string | null => {
    if (!raw) return null;
    const clean = raw.split(/[?#]/)[0].toLowerCase();
    if (clean.endsWith('.m3u8')) return 'HLS';
    if (clean.endsWith('.mp4') || clean.endsWith('.m4v')) return 'MP4';
    if (clean.endsWith('.mov')) return 'MOV';
    if (clean.endsWith('.webm')) return 'WebM';
    if (clean.endsWith('.mkv')) return 'MKV';
    if (clean.endsWith('.avi')) return 'AVI';
    if (clean.endsWith('.flv')) return 'FLV';
    if (clean.endsWith('.ts') || clean.endsWith('.m2ts')) return 'MPEG-TS';
    return null;
  };
  return checkPath(fileName) ?? checkPath(url);
}

/** Human-readable playback mode badge for live-matched Inspector video metadata. */
export function formatActivePlaybackModeLabel(state: ActiveVideoPlaybackState): string {
  switch (state.playbackMode) {
    case 'localFile':
      return '本地原片';
    case 'boundLocal':
      return '本地缓存视频';
    case 'onlineStream':
      return '在线流式播放';
    case 'embedPlayer':
      return '网页播放器';
    case 'socialAttachment':
      if (
        typeof state.attachmentCount === 'number' &&
        state.attachmentCount > 1 &&
        typeof state.attachmentIndex === 'number'
      ) {
        return `内嵌视频 #${state.attachmentIndex + 1}`;
      }
      return '内嵌视频';
  }
}

/** Formats a video playhead timestamp (`MM:SS` or `H:MM:SS`) for cover-frame confirmation toasts. */
export function formatVideoTimestamp(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds < 0) return '00:00';
  const total = Math.round(seconds);
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  if (h > 0) {
    return `${h}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
  }
  return `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
}

/**
 * Parses a user-entered timestamp (`SS`, `MM:SS`, or `H:MM:SS`, optionally with fractional seconds)
 * into non-negative seconds. Returns `null` for invalid strings.
 */
export function parseVideoTimestamp(raw: string): number | null {
  const cleaned = raw.trim().replace(/：/g, ':');
  if (!cleaned) return null;
  const parts = cleaned.split(':');
  if (parts.length > 3) return null;
  if (parts.length === 1) {
    if (!/^\d+(\.\d+)?$/.test(parts[0])) return null;
    const sec = Number(parts[0]);
    return Number.isFinite(sec) && sec >= 0 ? sec : null;
  }
  const lastPart = parts[parts.length - 1];
  if (!/^\d{1,2}(\.\d+)?$/.test(lastPart)) return null;
  const sec = Number(lastPart);
  if (!Number.isFinite(sec) || sec < 0 || sec >= 60) return null;
  if (parts.length === 2) {
    if (!/^\d+$/.test(parts[0])) return null;
    const min = Number(parts[0]);
    if (!Number.isFinite(min) || min < 0) return null;
    return min * 60 + sec;
  }
  if (!/^\d+$/.test(parts[0]) || !/^\d{1,2}$/.test(parts[1])) return null;
  const hr = Number(parts[0]);
  const min = Number(parts[1]);
  if (!Number.isFinite(hr) || !Number.isFinite(min) || hr < 0 || min < 0 || min >= 60) return null;
  return hr * 3600 + min * 60 + sec;
}

/** Formats a video clip's `[start, end]` range into compact `MM:SS – MM:SS` text. */
export function formatVideoClipRange(startSeconds: number, endSeconds: number): string {
  const start = Math.max(0, Number.isFinite(startSeconds) ? startSeconds : 0);
  const end = Math.max(start, Number.isFinite(endSeconds) ? endSeconds : start);
  if (Math.abs(end - start) < 0.05) {
    return formatVideoTimestamp(start);
  }
  return `${formatVideoTimestamp(start)} – ${formatVideoTimestamp(end)}`;
}

/** Returns all saved video clip annotations for an asset sorted chronologically. */
export function getVideoClipAnnotations(
  asset: Pick<AssetRecord, 'richMetadata'> | null | undefined,
): VideoClipAnnotation[] {
  const raw = asset?.richMetadata?.videoClipAnnotations;
  if (!Array.isArray(raw) || raw.length === 0) return [];
  return [...raw].sort(
    (a, b) =>
      a.startSeconds - b.startSeconds ||
      a.endSeconds - b.endSeconds ||
      wireDateToMs(a.createdAt) - wireDateToMs(b.createdAt),
  );
}

/** Returns `true` when a webpage URL points to a recognized video platform or direct video stream. */
export function isStreamableVideoUrl(rawUrl?: string | null): boolean {
  const trimmed = rawUrl?.trim();
  if (!trimmed) return false;
  let parsed: URL;
  try {
    parsed = new URL(trimmed);
  } catch {
    return false;
  }
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return false;
  const host = parsed.hostname.toLowerCase();
  const path = parsed.pathname.toLowerCase();
  if (
    host === 'youtube.com' ||
    host === 'www.youtube.com' ||
    host === 'm.youtube.com' ||
    host === 'youtu.be' ||
    host === 'www.youtu.be' ||
    host === 'bilibili.com' ||
    host === 'www.bilibili.com' ||
    host === 'm.bilibili.com' ||
    host === 'b23.tv' ||
    host === 'vimeo.com' ||
    host === 'www.vimeo.com' ||
    host === 'player.vimeo.com' ||
    host === 'dailymotion.com' ||
    host === 'www.dailymotion.com' ||
    host === 'dai.ly' ||
    host === 'geo.dailymotion.com'
  ) {
    return true;
  }
  if (
    ((host === 'douyin.com' ||
      host.endsWith('.douyin.com') ||
      host === 'iesdouyin.com' ||
      host.endsWith('.iesdouyin.com')) &&
      (path.includes('/video/') ||
        path.includes('/aweme/v1/play/') ||
        parsed.searchParams.has('modal_id'))) ||
    host === 'douyinvod.com' ||
    host.endsWith('.douyinvod.com')
  ) {
    return true;
  }
  if (host.startsWith('player.') || path.includes('/embed/') || path.includes('player.html')) {
    return true;
  }
  return /\.(mp4|m4v|mov|m3u8|webm)(\?|$)/i.test(trimmed);
}

// =========================================================================
// High-Resolution Video Resolution Picker, Managed Toolchain & Platform Auth
// =========================================================================

export type VideoAuthPlatform = 'bilibili' | 'youtube' | 'douyin';

export type VideoPreferredResolutionPreset = 'highest' | '2160' | '1440' | '1080' | '720';

export const VIDEO_PREFERRED_RESOLUTION_KEY = 'charkle.win.videoPreferredResolution.v1';

export function loadPreferredVideoResolution(): VideoPreferredResolutionPreset {
  if (typeof window === 'undefined') return 'highest';
  try {
    const raw = window.localStorage.getItem(VIDEO_PREFERRED_RESOLUTION_KEY);
    if (raw === 'highest' || raw === '2160' || raw === '1440' || raw === '1080' || raw === '720') {
      return raw;
    }
  } catch {
    // Ignore storage unavailability
  }
  return 'highest';
}

export function savePreferredVideoResolution(preset: VideoPreferredResolutionPreset): void {
  if (typeof window === 'undefined') return;
  try {
    window.localStorage.setItem(VIDEO_PREFERRED_RESOLUTION_KEY, preset);
  } catch {
    // Ignore storage unavailability
  }
}

export interface VideoPlatformAccountStatus {
  platform: VideoAuthPlatform;
  signedIn: boolean;
  displayName?: string | null;
  handle?: string | null;
  avatarUrl?: string | null;
  isVip: boolean;
  vipLabel?: string | null;
  cookieCount: number;
  updatedAt?: string | null;
}

export interface VideoDownloadToolchainStatus {
  ytDlpInstalled: boolean;
  ytDlpPath?: string | null;
  ytDlpVersion?: string | null;
  ffmpegInstalled: boolean;
  ffmpegPath?: string | null;
  ffmpegVersion?: string | null;
  jsRuntime?: string | null;
  readyForHighRes: boolean;
  installDir: string;
}

export interface VideoToolInstallProgress {
  tool: string;
  phase: string;
  message: string;
  downloadedBytes: number;
  totalBytes: number;
  fraction: number;
}

export interface VideoToolsInstallResult {
  toolchain: VideoDownloadToolchainStatus;
  ytDlpVersion?: string | null;
  ffmpegVersion?: string | null;
}

export interface VideoQualityOption {
  id: string;
  label: string;
  height: number;
  width?: number | null;
  fps?: number | null;
  codec?: string | null;
  fileSizeBytes?: number | null;
  formatSelector?: string | null;
  bilibiliQn?: number | null;
  requiresLogin: boolean;
  requiresVip: boolean;
  requiresFfmpeg: boolean;
  requiresYtDlp: boolean;
  isProgressive: boolean;
  badge?: string | null;
}

export interface VideoDownloadProbeResult {
  platform?: VideoAuthPlatform | null;
  platformLabel: string;
  title: string;
  durationSeconds?: number | null;
  account?: VideoPlatformAccountStatus | null;
  toolchain: VideoDownloadToolchainStatus;
  options: VideoQualityOption[];
  recommendedOptionId?: string | null;
  loginGuidance?: string | null;
  engineGuidance?: string | null;
}

export interface VideoDownloadPreference {
  qualityId?: string | null;
  maxHeight?: number | null;
  formatSelector?: string | null;
  bilibiliQn?: number | null;
  pinOffline?: boolean | null;
}

export type VideoDownloadStoragePolicy = 'temporaryCache' | 'pinnedOffline';

export const VIDEO_DOWNLOAD_STORAGE_POLICY_KEY = 'charkle.win.videoDownloadStoragePolicy.v1';

export function loadVideoDownloadStoragePolicy(): VideoDownloadStoragePolicy {
  if (typeof window === 'undefined') return 'temporaryCache';
  try {
    const raw = window.localStorage.getItem(VIDEO_DOWNLOAD_STORAGE_POLICY_KEY);
    if (raw === 'pinnedOffline' || raw === 'temporaryCache') {
      return raw;
    }
  } catch {
    // Ignore storage unavailability
  }
  return 'temporaryCache';
}

export function saveVideoDownloadStoragePolicy(policy: VideoDownloadStoragePolicy): void {
  if (typeof window === 'undefined') return;
  try {
    window.localStorage.setItem(VIDEO_DOWNLOAD_STORAGE_POLICY_KEY, policy);
  } catch {
    // Ignore storage unavailability
  }
}

export interface VideoAuthChangedEvent {
  platform: VideoAuthPlatform;
  status: VideoPlatformAccountStatus;
  autoClosed: boolean;
}

// =========================================================================
// Quick Look Layout Modes (Fill-Left vs. Cinema Mode) & Per-Format Overrides
// =========================================================================

export type QuickLookPreviewMode = 'fillLeft' | 'cinema';

export type QuickLookFormatModeSetting = 'global' | QuickLookPreviewMode;

export type QuickLookAssetFormatKey =
  | 'videoBookmark'
  | 'localVideo'
  | 'image'
  | 'socialPost'
  | 'webBookmark'
  | 'document'
  | 'audio'
  | 'model3D';

export interface QuickLookPreviewPreferences {
  globalMode: QuickLookPreviewMode;
  formatModes: Record<QuickLookAssetFormatKey, QuickLookFormatModeSetting>;
  /** Whether opening a video in Quick Look or Filmstrip automatically starts playback (default: false). */
  autoPlayVideo: boolean;
}

export const QUICKLOOK_PREVIEW_PREFS_KEY = 'charkle.win.quickLookPreviewPrefs.v1';

export const QUICKLOOK_ASSET_FORMAT_META: ReadonlyArray<{
  key: QuickLookAssetFormatKey;
  label: string;
  description: string;
}> = [
  {
    key: 'videoBookmark',
    label: '在线视频书签',
    description: 'Bilibili、YouTube、抖音视频及含视频网页',
  },
  {
    key: 'localVideo',
    label: '本地视频',
    description: '导入的 MP4、MOV、WebM 等视频文件',
  },
  {
    key: 'image',
    label: '图片与动图',
    description: '静态图片、GIF/WebP 动图与设计原稿',
  },
  {
    key: 'socialPost',
    label: '社交图文',
    description: '小红书、X、抖音图文、Pixiv、Instagram 等',
  },
  {
    key: 'webBookmark',
    label: '网页与仓库',
    description: '常规网页书签与 GitHub 仓库详情',
  },
  {
    key: 'document',
    label: '文档',
    description: 'PDF、Markdown 与纯文本文档',
  },
  {
    key: 'audio',
    label: '音频',
    description: '音乐、音效与录音文件',
  },
  {
    key: 'model3D',
    label: '3D 模型',
    description: 'GLB、OBJ、STL 等三维模型',
  },
];

export function createDefaultQuickLookPreviewPreferences(): QuickLookPreviewPreferences {
  return {
    globalMode: 'fillLeft',
    formatModes: {
      videoBookmark: 'global',
      localVideo: 'global',
      image: 'global',
      socialPost: 'global',
      webBookmark: 'global',
      document: 'global',
      audio: 'global',
      model3D: 'global',
    },
    autoPlayVideo: false,
  };
}

export function normalizeQuickLookPreviewPreferences(raw: unknown): QuickLookPreviewPreferences {
  const base = createDefaultQuickLookPreviewPreferences();
  if (!raw || typeof raw !== 'object') return base;
  const obj = raw as Record<string, unknown>;
  if (obj.globalMode === 'fillLeft' || obj.globalMode === 'cinema') {
    base.globalMode = obj.globalMode;
  }
  const fm = obj.formatModes;
  if (fm && typeof fm === 'object') {
    const rec = fm as Record<string, unknown>;
    for (const item of QUICKLOOK_ASSET_FORMAT_META) {
      const val = rec[item.key];
      if (val === 'global' || val === 'fillLeft' || val === 'cinema') {
        base.formatModes[item.key] = val;
      }
    }
  }
  if (typeof obj.autoPlayVideo === 'boolean') {
    base.autoPlayVideo = obj.autoPlayVideo;
  }
  return base;
}

export function loadQuickLookPreviewPreferences(): QuickLookPreviewPreferences {
  if (typeof window === 'undefined') return createDefaultQuickLookPreviewPreferences();
  try {
    const raw = window.localStorage.getItem(QUICKLOOK_PREVIEW_PREFS_KEY);
    if (!raw) return createDefaultQuickLookPreviewPreferences();
    return normalizeQuickLookPreviewPreferences(JSON.parse(raw));
  } catch {
    return createDefaultQuickLookPreviewPreferences();
  }
}

export function saveQuickLookPreviewPreferences(prefs: QuickLookPreviewPreferences): void {
  if (typeof window === 'undefined') return;
  try {
    window.localStorage.setItem(QUICKLOOK_PREVIEW_PREFS_KEY, JSON.stringify(prefs));
  } catch {
    // Ignore storage unavailability
  }
}

/** Classifies an asset into its Quick Look preview format bucket for per-format mode rules. */
export function classifyQuickLookAssetFormat(asset: AssetRecord): QuickLookAssetFormatKey {
  if (asset.mediaKind === 'video') {
    return 'localVideo';
  }
  const socialPost = asset.richMetadata?.socialPost;
  if (socialPost) {
    const hasSocialVideo =
      isZeroDownloadVideoBookmark(socialPost) ||
      hasPlayableBoundVideo(asset) ||
      Boolean(socialPost.hasVideo) ||
      (socialPost.attachments ?? []).some((att) => att.kind === 'video');
    return hasSocialVideo ? 'videoBookmark' : 'socialPost';
  }
  if (asset.richMetadata?.githubRepo) {
    return 'webBookmark';
  }
  if (asset.mediaKind === 'webBookmark') {
    const web = asset.richMetadata?.webPage;
    const hasWebVideo =
      hasPlayableBoundVideo(asset) ||
      Boolean(web?.hasVideo) ||
      (web?.attachments ?? []).some((att) => att.kind === 'video') ||
      isStreamableVideoUrl(asset.sourceURL);
    return hasWebVideo ? 'videoBookmark' : 'webBookmark';
  }
  if (asset.mediaKind === 'document') {
    return 'document';
  }
  if (asset.mediaKind === 'audio') {
    return 'audio';
  }
  if (asset.mediaKind === 'model3D') {
    return 'model3D';
  }
  return 'image';
}

/** Resolves the configured Quick Look preview mode (`fillLeft` or `cinema`) for an asset. */
export function resolveQuickLookPreviewMode(
  asset: AssetRecord,
  prefs: QuickLookPreviewPreferences,
): QuickLookPreviewMode {
  const key = classifyQuickLookAssetFormat(asset);
  const override = prefs.formatModes[key];
  if (override && override !== 'global') {
    return override;
  }
  return prefs.globalMode;
}

/**
 * Returns `true` when either the global default is non-default (`cinema`) or this asset's
 * specific format has an explicit per-format override (`fillLeft` / `cinema`).
 */
export function hasExplicitQuickLookModePreference(
  asset: AssetRecord,
  prefs: QuickLookPreviewPreferences,
): boolean {
  const key = classifyQuickLookAssetFormat(asset);
  const override = prefs.formatModes[key];
  return prefs.globalMode !== 'fillLeft' || (override != null && override !== 'global');
}

// =============================================================================
// Readable Originals, External Open, Title-Rename & Local Import Mode Contracts
// =============================================================================

export type LocalImportMode = 'ask' | 'copy' | 'move' | 'link';
export type RenameFileWithTitleMode = 'ask' | 'always';
export type LocalImportSurface = 'mainWindow' | 'background';
export type LocalImportResolution = LocalImportMode;

export interface AppPreferences {
  localImportMode: LocalImportMode;
  renameFileWithTitle: RenameFileWithTitleMode;
  autostartSilent: boolean;
}

export interface LocalImportMoveReport {
  moved: number;
  unverified: number;
  failed: number;
}

export interface OpenWithDefaultAppResult {
  opened: number;
  failed: number;
  error?: string | null;
}

export interface CollectClipboardResult {
  count: number;
  moveReport?: LocalImportMoveReport | null;
  linkSummary?: string | null;
  linkedCount?: number;
  copiedCount?: number;
}

/**
 * Mirrors Rust `AssetRecord::prefers_external_open_on_double_click` and Swift:
 * design files and non-PDF documents open directly in the system default app on double-click,
 * while images, videos, audio, 3D models, PDFs, and rich bookmarks stay in Quick Look.
 */
export function prefersExternalOpenOnDoubleClick(
  asset: Pick<AssetRecord, 'mediaKind' | 'fileName' | 'mimeType'> | null | undefined,
): boolean {
  if (!asset) return false;
  if (asset.mediaKind === 'designFile') return true;
  if (asset.mediaKind !== 'document') return false;
  const lowerName = (asset.fileName ?? '').trim().toLowerCase();
  const lowerMime = (asset.mimeType ?? '').trim().toLowerCase();
  if (lowerMime === 'application/pdf' || lowerName.endsWith('.pdf')) {
    return false;
  }
  return true;
}

function splitFileNameExtension(fileName: string): { stem: string; ext: string } {
  const lastSlash = Math.max(fileName.lastIndexOf('/'), fileName.lastIndexOf('\\'));
  const base = lastSlash >= 0 ? fileName.slice(lastSlash + 1) : fileName;
  const dot = base.lastIndexOf('.');
  if (dot <= 0 || dot === base.length - 1) {
    return { stem: base, ext: '' };
  }
  return { stem: base.slice(0, dot), ext: base.slice(dot + 1) };
}

function truncateGraphemes(input: string, maxGraphemes: number): string {
  if (maxGraphemes <= 0) return '';
  if (typeof Intl !== 'undefined' && typeof Intl.Segmenter === 'function') {
    const seg = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
    let out = '';
    let count = 0;
    for (const part of seg.segment(input)) {
      if (count >= maxGraphemes) break;
      out += part.segment;
      count += 1;
    }
    return out;
  }
  return Array.from(input).slice(0, maxGraphemes).join('');
}

/**
 * Mirrors Rust `AssetRecord::original_file_name_for_title` and `storage_file_name`:
 * sanitizes path separators & control characters, collapses whitespace, strips leading dots,
 * caps base at 80 graphemes, and preserves the original file extension.
 */
export function computeOriginalFileNameForTitle(currentFileName: string, title: string): string {
  const { ext } = splitFileNameExtension(currentFileName);
  const replaced = Array.from(title)
    .map((ch) => {
      const code = ch.codePointAt(0) ?? 0;
      if (ch === '/' || ch === '\\' || ch === ':' || code < 0x20 || code === 0x7f) {
        return '-';
      }
      return ch;
    })
    .join('');
  const collapsed = replaced.replace(/\s+/g, ' ').trim().replace(/^\.+/, '').trim();
  if (!collapsed) return currentFileName;
  const capped = truncateGraphemes(collapsed, 80).trim();
  if (!capped) return currentFileName;
  return ext ? `${capped}.${ext}` : capped;
}

/**
 * Resolves the effective import behavior given preference, surface, explicit modifier/shortcut
 * override, and whether any dropped/pasted sources are eligible to be moved.
 */
export function resolveLocalImportMode(
  preference: LocalImportMode,
  surface: LocalImportSurface,
  overrideMode: LocalImportMode | null | undefined,
  hasMovableSources: boolean,
  hasLinkableSources = false,
): LocalImportResolution {
  switch (overrideMode ?? preference) {
    case 'move': return hasMovableSources ? 'move' : 'copy';
    case 'link': return hasLinkableSources ? 'link' : 'copy';
    case 'ask': return surface === 'mainWindow' && (hasMovableSources || hasLinkableSources) ? 'ask' : 'copy';
    case 'copy': return 'copy';
  }
}

export function formatLinkedImportSummary(
  assets: AssetRecord[],
  importedSummary?: string | null,
): string | null {
  const count = assets.filter((asset) => asset.linkedOriginalPath).length;
  const copiedCount = Math.max(0, assets.length - count);
  const prefix = importedSummary?.trim() ?? '';
  if (count === 0) {
    return prefix.length > 0 ? prefix : null;
  }
  if (prefix.length > 0) {
    return copiedCount === 0
      ? `${prefix}，已连接原文件`
      : `${prefix}（${count} 项已连接，${copiedCount} 项已复制）`;
  }
  return copiedCount === 0
    ? `已连接导入 ${count} 项素材，原文件保留在原目录`
    : `已连接导入 ${count} 项素材，其余 ${copiedCount} 项已复制入库`;
}

/** Canonical move-result summary copy (`ORIGINALS_AND_IMPORT_SYNC_SPEC.md` §6.6 & macOS `305de02`). */
export function formatLocalImportMoveSummary(
  report: LocalImportMoveReport,
  importedSummary?: string | null,
): string | null {
  const prefix = importedSummary?.trim() ?? '';
  const hasPrefix = prefix.length > 0;
  const hasUnmoved = report.unverified > 0 || report.failed > 0;

  if (!hasUnmoved) {
    if (report.moved > 0) {
      return hasPrefix
        ? `${prefix}，原文件已移至系统回收站`
        : `已导入素材，${report.moved} 项原文件已移至系统回收站`;
    }
    return hasPrefix ? prefix : null;
  }

  const details: string[] = [];
  if (report.moved > 0) {
    details.push(`${report.moved} 项原文件已移至系统回收站`);
  }
  if (report.unverified > 0) {
    details.push(`${report.unverified} 项与导入内容不一致，已保留原文件`);
  }
  if (report.failed > 0) {
    details.push(`${report.failed} 项无法移至系统回收站，已保留原文件`);
  }
  if (details.length === 0) return hasPrefix ? prefix : null;
  const detailText = details.join('；');
  return hasPrefix ? `${prefix}；${detailText}` : `已导入素材；${detailText}`;
}

// ---------------------------------------------------------------------------
// Batch Original Export, Clipboard Feedback & Download Activity
// ---------------------------------------------------------------------------

export interface ClipboardCopyResult {
  copied: number;
  failed: number;
  cancelled: boolean;
}

export type OriginalDownloadSource = 'drag' | 'copy' | 'cut';

export type OriginalDownloadItemStatus =
  | 'waiting'
  | 'downloading'
  | 'completed'
  | 'failed'
  | 'cancelled';

export interface OriginalDownloadItemSnapshot {
  id: string;
  name: string;
  size: number;
  status: OriginalDownloadItemStatus;
  failureReason?: string | null;
  startedAtMs?: number | null;
  bytes: number;
  expected?: number | null;
  receivedByteProgress: boolean;
  deliveryStatus:
    | { kind: 'cancelled' | 'timedOut' | 'failed' | 'delivered' }
    | { kind: 'writeFailed' | 'savedWithDifferentName'; detail: string }
    | null;
  canRetryDownload: boolean;
  hasIssue: boolean;
}

export interface OriginalDownloadBatchSnapshot {
  id: string;
  source: OriginalDownloadSource;
  sourceLabel: string;
  startedAtMs: number;
  isActive: boolean;
  hasPendingDownloads: boolean;
  awaitingDelivery: boolean;
  completedCount: number;
  failedCount: number;
  items: OriginalDownloadItemSnapshot[];
}

export interface OriginalDownloadSummaryEvent {
  message: string;
  tone: 'info' | 'warning';
}

export interface OriginalDownloadBackgroundStatusEvent {
  message: string;
  isActive: boolean;
}

export function normalizeClipboardCopyResult(
  raw: ClipboardCopyResult | number | null | undefined,
): ClipboardCopyResult {
  if (typeof raw === 'number') {
    return {
      copied: Math.max(0, raw),
      failed: 0,
      cancelled: false,
    };
  }
  if (!raw || typeof raw !== 'object') {
    return { copied: 0, failed: 0, cancelled: false };
  }
  return {
    copied: Math.max(0, raw.copied ?? 0),
    failed: Math.max(0, raw.failed ?? 0),
    cancelled: Boolean(raw.cancelled),
  };
}

/**
 * Exact clipboard copy receipt copy (`BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md` §2.2).
 */
export function formatClipboardCopyFeedback(
  result: ClipboardCopyResult,
): { message: string; tone: 'success' | 'warning' } | null {
  if (result.cancelled) return null;
  if (result.copied === 0 && result.failed > 0) {
    return {
      message: '原文件下载失败，没有拷贝任何素材',
      tone: 'warning',
    };
  }
  if (result.copied > 0 && result.failed > 0) {
    return {
      message: `已拷贝 ${result.copied} 项素材到剪贴板；${result.failed} 项原文件下载失败，未拷贝`,
      tone: 'warning',
    };
  }
  if (result.copied > 0) {
    return {
      message: `已拷贝 ${result.copied} 项素材到剪贴板`,
      tone: 'success',
    };
  }
  return null;
}

/**
 * Pure Chinese elapsed/ETA duration formatter independent of system OS locale
 * (`BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md` §2.1).
 */
export function formatChineseDuration(seconds: number): string {
  const total =
    Number.isFinite(seconds) && seconds > 0 ? Math.floor(seconds) : 0;
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const secs = total % 60;
  if (hours > 0) {
    if (minutes > 0) return `${hours} 小时 ${minutes} 分`;
    if (secs > 0) return `${hours} 小时 ${secs} 秒`;
    return `${hours} 小时`;
  }
  if (minutes > 0) {
    if (secs > 0) return `${minutes} 分 ${secs} 秒`;
    return `${minutes} 分`;
  }
  return `${secs} 秒`;
}

/** Formats file transfer byte counts cleanly (decimal file units matching macOS ByteCountFormatter). */
export function formatDownloadBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let value = bytes;
  let idx = 0;
  while (value >= 1000 && idx < units.length - 1) {
    value /= 1000;
    idx += 1;
  }
  if (idx === 0) return `${Math.round(value)} B`;
  return `${value >= 100 ? value.toFixed(0) : value.toFixed(1)} ${units[idx]}`;
}

/** Middle-truncates a long filename while preserving its extension and leading characters. */
export function middleTruncateFileName(name: string, maxChars = 34): string {
  const chars = Array.from(name);
  if (chars.length <= maxChars) return name;
  const tailLen = Math.min(12, Math.max(6, Math.floor(maxChars * 0.35)));
  const headLen = Math.max(4, maxChars - tailLen - 1);
  return `${chars.slice(0, headLen).join('')}…${chars.slice(-tailLen).join('')}`;
}
