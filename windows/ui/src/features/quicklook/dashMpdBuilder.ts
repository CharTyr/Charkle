import type {
  VideoDashAudioTrack,
  VideoDashManifest,
  VideoDashVideoTrack,
  VideoDirectStream,
  VideoStreamQualityPreference,
} from '../../types/domain';

export type MediaTypeSupportChecker = (mimeWithCodecs: string) => boolean;

export type StreamUaPreset = 'browser' | 'ios-youtube' | 'android-youtube';

export function inferStreamUaPreset(headers: Record<string, string> | undefined): StreamUaPreset {
  const ua = (headers?.['User-Agent'] ?? headers?.['user-agent'] ?? '').toLowerCase();
  if (ua.includes('ios.youtube')) return 'ios-youtube';
  if (ua.includes('android.youtube')) return 'android-youtube';
  return 'browser';
}

export function extractStreamReferer(headers: Record<string, string> | undefined): string | null {
  const raw = headers?.Referer ?? headers?.referer ?? null;
  return raw && raw.trim() ? raw.trim() : null;
}

export function supportsMediaSourceExtensions(): boolean {
  if (typeof window === 'undefined') return false;
  const mse = (window as Window & { MediaSource?: typeof MediaSource }).MediaSource;
  return Boolean(mse && typeof mse.isTypeSupported === 'function');
}

export function defaultMediaTypeChecker(mimeWithCodecs: string): boolean {
  if (!supportsMediaSourceExtensions()) return false;
  try {
    return MediaSource.isTypeSupported(mimeWithCodecs);
  } catch {
    return false;
  }
}

export function isDashTrackSupported(
  mimeType: string,
  codecs: string,
  checker: MediaTypeSupportChecker = defaultMediaTypeChecker,
): boolean {
  const cleanMime = mimeType.trim();
  const cleanCodecs = codecs.trim();
  if (!cleanMime || !cleanCodecs) return false;
  return checker(`${cleanMime}; codecs="${cleanCodecs}"`);
}

function escapeXml(raw: string): string {
  return raw
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function dashVideoCodecPriority(track: VideoDashVideoTrack): number {
  const label = (track.codecLabel ?? track.codecs).toUpperCase();
  if (label.includes('H.264') || label.startsWith('AVC')) return 4;
  if (label.includes('VP9') || label.startsWith('VP09')) return 3;
  if (label.includes('AV1') || label.startsWith('AV01')) return 2;
  if (label.includes('HEVC') || label.startsWith('HEV') || label.startsWith('HVC')) return 1;
  return 0;
}

function dashAudioCodecPriority(track: VideoDashAudioTrack): number {
  const lower = track.codecs.toLowerCase();
  if (lower.startsWith('mp4a')) return 3;
  if (lower.startsWith('opus')) return 2;
  return 1;
}

export function formatShortQualityLabel(
  height?: number | null,
  fps?: number | null,
  fallbackLabel?: string | null,
): string {
  const highFps = typeof fps === 'number' && fps >= 50 ? '60' : '';
  if (typeof height === 'number' && height > 0) {
    if (height >= 4000) return `8K${highFps}`;
    if (height >= 2000) return `4K${highFps}`;
    if (height >= 1350) return `2K${highFps}`;
    if (height >= 1000) return `1080P${highFps}`;
    if (height >= 680) return `720P${highFps}`;
    if (height >= 450) return '480P';
    if (height >= 340) return '360P';
    return `${height}P`;
  }
  const trimmed = fallbackLabel?.trim();
  if (trimmed) {
    return trimmed.length > 10 ? trimmed.slice(0, 10) : trimmed;
  }
  return '标清';
}

export function formatLongQualityLabel(
  height?: number | null,
  fps?: number | null,
  fallbackLabel?: string | null,
): string {
  const trimmed = fallbackLabel?.trim();
  if (trimmed) return trimmed;
  const highFps = typeof fps === 'number' && fps >= 50 ? ' 60帧' : '';
  if (typeof height === 'number' && height > 0) {
    if (height >= 4000) return `8K 超高清${highFps}`;
    if (height >= 2000) return `4K 超清${highFps}`;
    if (height >= 1350) return `2K 超清${highFps}`;
    if (height >= 1000) return `1080P 高清${highFps}`;
    if (height >= 680) return `720P 高清${highFps}`;
    if (height >= 450) return '480P 清晰';
    return `${height}P 流畅`;
  }
  return '标准清晰度';
}

export interface SynthesizedDashMpd {
  xml: string;
  selectedVideoTracks: VideoDashVideoTrack[];
  selectedAudioTracks: VideoDashAudioTrack[];
  trackByRepId: Record<string, VideoDashVideoTrack>;
}

/**
 * Filters a structured `VideoDashManifest` against live `MediaSource.isTypeSupported(...)`, picks
 * the most compatible hardware-decodable codec per quality tier (e.g. automatically choosing AV1
 * or H.264 when a Windows PC lacks the optional HEVC codec extension), and synthesizes a standards-
 * compliant static MPEG-DASH `<MPD>` XML whose `<BaseURL>` entries route cleanly through
 * `charkle-media://localhost/proxy-video-stream`.
 */
export function buildDashMpdXml(
  manifest: VideoDashManifest,
  resolveStreamUrl: (rawUrl: string, headers: Record<string, string>) => string,
  checker: MediaTypeSupportChecker = defaultMediaTypeChecker,
): SynthesizedDashMpd | null {
  if (!manifest || manifest.durationMs <= 0 || manifest.videoTracks.length === 0) {
    return null;
  }

  // Group supported video tracks by logical quality tier (`bilibiliQn` or `height:fpsBucket`)
  // and keep the best supported codec for each tier.
  const bestByTier = new Map<string, VideoDashVideoTrack>();
  for (const track of manifest.videoTracks) {
    if (!track.baseUrl || !track.initRange || !track.indexRange) continue;
    if (!isDashTrackSupported(track.mimeType, track.codecs, checker)) continue;
    const fpsBucket = track.fps && track.fps >= 50 ? 60 : 30;
    const tierKey =
      track.bilibiliQn != null ? `qn:${track.bilibiliQn}` : `h:${track.height}:f:${fpsBucket}`;
    const existing = bestByTier.get(tierKey);
    if (!existing) {
      bestByTier.set(tierKey, track);
      continue;
    }
    const curRank = dashVideoCodecPriority(track);
    const prevRank = dashVideoCodecPriority(existing);
    if (curRank > prevRank || (curRank === prevRank && track.bandwidth > existing.bandwidth)) {
      bestByTier.set(tierKey, track);
    }
  }

  const selectedVideoTracks = Array.from(bestByTier.values()).sort((a, b) => {
    const qnDiff = (b.bilibiliQn ?? 0) - (a.bilibiliQn ?? 0);
    if (qnDiff !== 0) return qnDiff;
    const hDiff = b.height - a.height;
    if (hDiff !== 0) return hDiff;
    const fpsDiff = (b.fps ?? 0) - (a.fps ?? 0);
    if (fpsDiff !== 0) return fpsDiff;
    return b.bandwidth - a.bandwidth;
  });

  if (selectedVideoTracks.length === 0) {
    return null;
  }

  const selectedAudioTracks = manifest.audioTracks
    .filter(
      (a) =>
        Boolean(a.baseUrl && a.initRange && a.indexRange) &&
        isDashTrackSupported(a.mimeType, a.codecs, checker),
    )
    .sort((a, b) => {
      const rankDiff = dashAudioCodecPriority(b) - dashAudioCodecPriority(a);
      if (rankDiff !== 0) return rankDiff;
      return b.bandwidth - a.bandwidth;
    });

  // If the manifest originally carried audio tracks (non-silent video) yet NONE are supported,
  // bail out cleanly so caller falls back to progressive MP4 instead of playing silent video.
  if (manifest.audioTracks.length > 0 && selectedAudioTracks.length === 0) {
    return null;
  }

  const durationSec = Math.max(0.1, manifest.durationMs / 1000);
  const minBufferSec = Math.max(1.5, (manifest.minBufferTimeMs ?? 1500) / 1000);

  // Group representations by mimeType so MP4 and WebM tracks sit in distinct AdaptationSets
  const videoByMime = new Map<string, VideoDashVideoTrack[]>();
  const trackByRepId: Record<string, VideoDashVideoTrack> = {};
  for (const track of selectedVideoTracks) {
    trackByRepId[track.id] = track;
    const list = videoByMime.get(track.mimeType) ?? [];
    list.push(track);
    videoByMime.set(track.mimeType, list);
  }

  const audioByMime = new Map<string, VideoDashAudioTrack[]>();
  for (const track of selectedAudioTracks) {
    const list = audioByMime.get(track.mimeType) ?? [];
    list.push(track);
    audioByMime.set(track.mimeType, list);
  }

  const lines: string[] = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    `<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" mediaPresentationDuration="PT${durationSec.toFixed(3)}S" minBufferTime="PT${minBufferSec.toFixed(3)}S">`,
    `  <Period id="0" duration="PT${durationSec.toFixed(3)}S">`,
  ];

  let adaptIdx = 0;
  for (const [mimeType, tracks] of videoByMime.entries()) {
    lines.push(
      `    <AdaptationSet id="${adaptIdx++}" contentType="video" mimeType="${escapeXml(mimeType)}" segmentAlignment="true" startWithSAP="1">`,
    );
    for (const track of tracks) {
      const attrs = [
        `id="${escapeXml(track.id)}"`,
        `bandwidth="${Math.max(1, Math.round(track.bandwidth))}"`,
        `codecs="${escapeXml(track.codecs)}"`,
        track.width ? `width="${track.width}"` : '',
        track.height ? `height="${track.height}"` : '',
        track.frameRate ? `frameRate="${escapeXml(track.frameRate)}"` : '',
        track.sar ? `sar="${escapeXml(track.sar)}"` : '',
      ]
        .filter(Boolean)
        .join(' ');
      lines.push(`      <Representation ${attrs}>`);
      const allUrls = [track.baseUrl, ...(track.backupUrls ?? [])];
      for (const rawUrl of allUrls) {
        const proxied = resolveStreamUrl(rawUrl, manifest.httpHeaders);
        lines.push(`        <BaseURL>${escapeXml(proxied)}</BaseURL>`);
      }
      lines.push(`        <SegmentBase indexRange="${escapeXml(track.indexRange)}">`);
      lines.push(`          <Initialization range="${escapeXml(track.initRange)}"/>`);
      lines.push('        </SegmentBase>');
      lines.push('      </Representation>');
    }
    lines.push('    </AdaptationSet>');
  }

  for (const [mimeType, tracks] of audioByMime.entries()) {
    lines.push(
      `    <AdaptationSet id="${adaptIdx++}" contentType="audio" mimeType="${escapeXml(mimeType)}" segmentAlignment="true" startWithSAP="1">`,
    );
    for (const track of tracks) {
      const attrs = [
        `id="${escapeXml(track.id)}"`,
        `bandwidth="${Math.max(1, Math.round(track.bandwidth))}"`,
        `codecs="${escapeXml(track.codecs)}"`,
      ].join(' ');
      lines.push(`      <Representation ${attrs}>`);
      const allUrls = [track.baseUrl, ...(track.backupUrls ?? [])];
      for (const rawUrl of allUrls) {
        const proxied = resolveStreamUrl(rawUrl, manifest.httpHeaders);
        lines.push(`        <BaseURL>${escapeXml(proxied)}</BaseURL>`);
      }
      lines.push(`        <SegmentBase indexRange="${escapeXml(track.indexRange)}">`);
      lines.push(`          <Initialization range="${escapeXml(track.initRange)}"/>`);
      lines.push('        </SegmentBase>');
      lines.push('      </Representation>');
    }
    lines.push('    </AdaptationSet>');
  }

  lines.push('  </Period>');
  lines.push('</MPD>');

  return {
    xml: lines.join('\n'),
    selectedVideoTracks,
    selectedAudioTracks,
    trackByRepId,
  };
}

/**
 * Picks the best matching track index (sorted highest-first) for a saved resolution preference.
 */
export function pickPreferredTrackIndex(
  heights: Array<number | null | undefined>,
  pref: VideoStreamQualityPreference,
): number {
  if (heights.length === 0) return 0;
  if (pref === 'auto' || pref === 'highest') return 0;
  const targetHeight = Number(pref);
  if (!Number.isFinite(targetHeight) || targetHeight <= 0) return 0;
  const exactOrBelow = heights.findIndex(
    (h) => typeof h === 'number' && h > 0 && h <= targetHeight,
  );
  if (exactOrBelow >= 0) return exactOrBelow;
  return heights.length - 1;
}

/**
 * Maps a numeric video height to the nearest persisted stream preference token.
 */
export function heightToStreamQualityPreference(
  height?: number | null,
): VideoStreamQualityPreference {
  if (!height || height <= 0) return 'highest';
  if (height >= 2000) return '2160';
  if (height >= 1350) return '1440';
  if (height >= 1000) return '1080';
  if (height >= 680) return '720';
  if (height >= 450) return '480';
  return '360';
}

/**
 * Extracts deduplicated progressive MP4 streams with distinct resolutions for manual switching.
 */
export function getSelectableProgressiveStreams(
  streams: VideoDirectStream[],
): Array<{ stream: VideoDirectStream; index: number; label: string; shortLabel: string }> {
  return streams
    .map((stream, index) => ({
      stream,
      index,
      label: formatLongQualityLabel(stream.height, stream.fps, stream.label),
      shortLabel: formatShortQualityLabel(stream.height, stream.fps, stream.label),
    }))
    .filter((entry) => !entry.stream.isHls);
}
