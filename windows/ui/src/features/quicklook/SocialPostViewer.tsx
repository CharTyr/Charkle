import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  ArrowDownload16Regular,
  ArrowSync16Regular,
  Camera16Regular,
  Checkmark16Regular,
  ChevronDown12Regular,
  Cloud16Regular,
  FolderOpen16Regular,
  ImageAdd20Regular,
  ImageMultiple16Regular,
  ImageOff20Regular,
  Open16Regular,
  VideoClip16Regular,
  VideoClip24Regular,
} from '@fluentui/react-icons';
import { getTransport, isTauriRuntime } from '../../api/transport';
import { DropdownMenu, MenuItem, MenuSeparator, Tooltip, formatBytes } from '../../design-system';
import {
  getEffectiveSocialAttachments,
  useCoordinatorStore,
  useLibraryStore,
} from '../../stores';
import {
  formatSocialDisplayHandle,
  formatVideoDurationText,
  getVideoClipAnnotations,
  hasPlayableBoundVideo,
  inferVideoContainerFromNameOrUrl,
  isVerticalSocialFeedPlatform,
  isVideoSocialPlatform,
  isZeroDownloadVideoBookmark,
  mergeVideoTechnicalMetadata,
  resolveSocialMediaUrl,
  type AssetRecord,
  type QuickLookPreviewMode,
  type SocialMediaAttachment,
  type VideoTechnicalMetadata,
} from '../../types/domain';
import { CharkleVideoPlayer } from './CharkleVideoPlayer';
import { formatShortQualityLabel } from './dashMpdBuilder';
import {
  QuickLookBoundLocalVideoView,
  QuickLookStreamingVideoView,
  captureVideoElementFrameJpeg,
  type CapturedVideoFrame,
} from './QuickLookStreamingVideoView';
import { VideoClipAnnotationPanel } from './VideoClipAnnotationPanel';
import { VideoDownloadModal } from '../video/VideoDownloadModal';

function withMediaCacheBust(url: string, version?: string | number | null): string {
  if (version == null || version === '' || url.startsWith('data:') || url.startsWith('blob:')) {
    return url;
  }
  const sep = url.includes('?') ? '&' : '?';
  return `${url}${sep}v=${encodeURIComponent(String(version))}`;
}

export interface SocialPostViewerProps {
  asset: AssetRecord;
  previewMode?: QuickLookPreviewMode;
}

const SocialAttachmentVideo: React.FC<{
  assetId: string;
  rawUrl: string;
  src?: string;
  poster?: string;
  attachmentIndex: number;
  attachmentCount: number;
  isPrimaryAttachment?: boolean;
  isBoundLocal?: boolean;
  previewMode?: QuickLookPreviewMode;
  onError: () => void;
  videoElRef?: React.MutableRefObject<HTMLVideoElement | null>;
  onVideoElementChange?: (video: HTMLVideoElement | null) => void;
}> = ({
  assetId,
  rawUrl,
  src,
  poster,
  attachmentIndex,
  attachmentCount,
  isPrimaryAttachment = false,
  isBoundLocal = false,
  previewMode = 'fillLeft',
  onError,
  videoElRef,
  onVideoElementChange,
}) => {
  const autoPlayVideo = useCoordinatorStore((s) => s.quickLookPreviewPrefs.autoPlayVideo);
  const videoElRefHolder = useRef(videoElRef);
  videoElRefHolder.current = videoElRef;
  const onVideoElementChangeRef = useRef(onVideoElementChange);
  onVideoElementChangeRef.current = onVideoElementChange;

  const handleVideoElementChange = useCallback((node: HTMLVideoElement | null) => {
    if (videoElRefHolder.current) {
      videoElRefHolder.current.current = node;
    }
    onVideoElementChangeRef.current?.(node);
  }, []);

  const isHls = Boolean(src && src.toLowerCase().includes('.m3u8'));

  const handlePlaybackMetadataChange = useCallback(
    (snapshot: { metadata: VideoTechnicalMetadata; streamUrl?: string | null; isPlaying: boolean }) => {
      const store = useCoordinatorStore.getState();
      const existing = store.activeVideoPlayback;
      const isAlreadyOwner =
        existing?.assetId === assetId &&
        (existing.attachmentIndex ?? 0) === attachmentIndex;
      const canClaimInitial =
        isPrimaryAttachment && (!existing || existing.assetId !== assetId);

      if (!snapshot.isPlaying && !isAlreadyOwner && !canClaimInitial) {
        return;
      }

      const merged = mergeVideoTechnicalMetadata(snapshot.metadata, {
        containerFormat: isHls
          ? 'HLS'
          : inferVideoContainerFromNameOrUrl(null, null, rawUrl),
      });
      store.setActiveVideoPlayback({
        assetId,
        playbackMode: isBoundLocal ? 'boundLocal' : 'socialAttachment',
        streamUrl: isBoundLocal ? null : rawUrl,
        attachmentIndex,
        attachmentCount,
        isPlaying: snapshot.isPlaying,
        metadata: merged,
      });
    },
    [assetId, rawUrl, attachmentIndex, attachmentCount, isPrimaryAttachment, isBoundLocal, isHls],
  );

  useEffect(() => {
    return () => {
      const store = useCoordinatorStore.getState();
      const cur = store.activeVideoPlayback;
      if (cur?.assetId === assetId && (cur.attachmentIndex ?? 0) === attachmentIndex) {
        store.clearActiveVideoPlayback(assetId);
      }
    };
  }, [assetId, attachmentIndex]);

  return (
    <CharkleVideoPlayer
      mediaKey={src ?? ''}
      src={src}
      srcIsHls={isHls}
      poster={poster}
      stageTestId="social-attachment-video-stage"
      autoPlay={autoPlayVideo}
      enableResilientRetry
      onFatalError={onError}
      onAdaptiveError={onError}
      onVideoElementChange={handleVideoElementChange}
      onPlaybackMetadataChange={handlePlaybackMetadataChange}
      stageClassName={[
        'w-full rounded-[var(--win-radius-card)] border border-[var(--border-hairline)]',
        previewMode === 'cinema' ? 'max-h-[68vh]' : 'max-h-[54vh]',
      ].join(' ')}
      videoClassName={[
        'w-full h-full bg-black object-contain',
        previewMode === 'cinema' ? 'max-h-[68vh]' : 'max-h-[54vh]',
      ].join(' ')}
    />
  );
};

const PLATFORM_META: Record<
  string,
  { name: string; openLabel: string; badgeBg: string; noun: string }
> = {
  x: { name: 'X', openLabel: '在 X 中打开', badgeBg: '#18181B', noun: '推文' },
  threads: { name: 'Threads', openLabel: '在 Threads 中打开', badgeBg: '#27272A', noun: '贴文' },
  bluesky: { name: 'Bluesky', openLabel: '在 Bluesky 中打开', badgeBg: '#0284C7', noun: '贴文' },
  xiaohongshu: { name: '小红书', openLabel: '在小红书中打开', badgeBg: '#FF2442', noun: '笔记' },
  pixiv: { name: 'Pixiv', openLabel: '在 Pixiv 打开', badgeBg: '#0096FA', noun: '作品' },
  instagram: { name: 'Instagram', openLabel: '在 Instagram 打开', badgeBg: '#D93B58', noun: '贴文' },
  youtube: { name: 'YouTube', openLabel: '在 YouTube 打开', badgeBg: '#FF0033', noun: '视频' },
  bilibili: { name: 'Bilibili', openLabel: '在 B 站打开', badgeBg: '#FB7299', noun: '视频' },
  douyin: { name: '抖音', openLabel: '在抖音中打开', badgeBg: '#161823', noun: '作品' },
};

export const SocialPostViewer: React.FC<SocialPostViewerProps> = ({
  asset,
  previewMode = 'fillLeft',
}) => {
  const post = asset.richMetadata?.socialPost;
  const destination = useCoordinatorStore((s) => s.destination);
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const extractSocialAttachment = useLibraryStore((s) => s.extractSocialAttachment);
  const extractAllSocialAttachments = useLibraryStore((s) => s.extractAllSocialAttachments);
  const releaseBookmarkLocalVideos = useLibraryStore((s) => s.releaseBookmarkLocalVideos);
  const refreshRichAsset = useLibraryStore((s) => s.refreshRichAsset);
  const updateAssets = useLibraryStore((s) => s.updateAssets);
  const updateAssetCoverImage = useLibraryStore((s) => s.updateAssetCoverImage);
  const thumbnailRevisions = useLibraryStore((s) => s.thumbnailRevisions);
  const videoRevisions = useLibraryStore((s) => s.videoRevisions);

  const [extractingKey, setExtractingKey] = useState<string | null>(null);
  const [releasingLocalVideo, setReleasingLocalVideo] = useState(false);
  const [videoDownloadTarget, setVideoDownloadTarget] = useState<{
    attachment: SocialMediaAttachment;
    index: number;
  } | null>(null);
  const [retrying, setRetrying] = useState(false);
  const [capturingInlineCover, setCapturingInlineCover] = useState(false);
  const [avatarFailed, setAvatarFailed] = useState(false);
  const [failedMediaKeys, setFailedMediaKeys] = useState<Record<string, boolean>>({});
  const [fallbackThumbKeys, setFallbackThumbKeys] = useState<Record<string, boolean>>({});
  const [localVideoFailedKeys, setLocalVideoFailedKeys] = useState<Record<string, boolean>>({});
  const [playerRemountNonce, setPlayerRemountNonce] = useState(0);
  const [boundVideoEl, setBoundVideoEl] = useState<HTMLVideoElement | null>(null);
  const [streamingVideoEl, setStreamingVideoEl] = useState<HTMLVideoElement | null>(null);
  const [inlineVideoEl, setInlineVideoEl] = useState<HTMLVideoElement | null>(null);
  const primaryVideoRef = useRef<HTMLVideoElement | null>(null);

  useEffect(() => {
    setAvatarFailed(false);
    setFailedMediaKeys({});
    setFallbackThumbKeys({});
    setLocalVideoFailedKeys({});
    setPlayerRemountNonce(0);
    setRetrying(false);
    setExtractingKey(null);
    setReleasingLocalVideo(false);
    setVideoDownloadTarget(null);
    setCapturingInlineCover(false);
  }, [asset.id]);

  const attachments = useMemo(() => getEffectiveSocialAttachments(post), [post]);

  if (!post) return null;

  const inTauri = isTauriRuntime();
  const fallbackPlatformName =
    typeof post.platform === 'string' && post.platform.trim() ? post.platform.trim() : '社交动态';
  const platform = PLATFORM_META[post.platform] ?? {
    name: fallbackPlatformName,
    openLabel: '查看原帖',
    badgeBg: '#52525B',
    noun: '动态',
  };
  const isVerticalFeed = isVerticalSocialFeedPlatform(post.platform);
  const isVideoPlatform = isVideoSocialPlatform(post.platform);
  const useStreamingVideoViewer = isZeroDownloadVideoBookmark(post);
  const hasBoundLocalVideo = hasPlayableBoundVideo(asset);
  const displayHandle = formatSocialDisplayHandle(post);
  const videoDurationText = formatVideoDurationText(
    post.videoDurationSeconds ?? asset.durationSeconds,
  );
  const videoSummaryText = post.videoSummary?.trim() || '';
  const videoOutlineItems = Array.isArray(post.videoOutline)
    ? post.videoOutline.filter((line) => line.trim().length > 0)
    : [];
  const thumbRev = thumbnailRevisions[asset.id] ?? 0;
  const localCoverUrl = withMediaCacheBust(
    getTransport().thumbnailUrl(asset.id, 'preview1400'),
    thumbRev > 0 ? `${String(asset.updatedAt ?? 0)}-${thumbRev}` : asset.updatedAt,
  );
  const remoteCoverSrc = resolveSocialMediaUrl(
    attachments[0]?.thumbnailURL ||
      post.mediaThumbnailURLs?.[0] ||
      post.mediaURLs?.[0],
    inTauri,
  );
  const videoCoverSrc = inTauri || thumbRev > 0 ? localCoverUrl : remoteCoverSrc || localCoverUrl;
  const videoRev = videoRevisions[asset.id] ?? 0;
  const boundLocalVideoSrc = withMediaCacheBust(
    getTransport().originalUrl(asset.id),
    `${asset.contentHash || asset.fileName || asset.id}-${videoRev}-${playerRemountNonce}`,
  );
  const firstVideoIdx = attachments.findIndex((a) => a.kind === 'video');
  const avatarSrc = resolveSocialMediaUrl(post.authorAvatarURL, inTauri);
  const useSingleColumn =
    attachments.length === 1 ||
    attachments.some((a) => a.kind === 'video' || a.kind === 'gif');
  const isVerticalMultiGrid =
    isVerticalFeed && !useStreamingVideoViewer && !useSingleColumn && attachments.length > 1;
  const primaryStreamingVideoAttachment: SocialMediaAttachment = (() => {
    const firstVideoAtt = attachments.find((a) => a.kind === 'video');
    const targetUrl = isVideoPlatform
      ? post.originalURL
      : firstVideoAtt?.url?.trim() || post.videoURL?.trim() || post.originalURL;
    return {
      id: 'video-bookmark-0',
      kind: 'video',
      url: targetUrl,
      thumbnailURL:
        firstVideoAtt?.thumbnailURL ??
        post.mediaThumbnailURLs?.[0] ??
        post.mediaURLs?.[0] ??
        null,
    };
  })();

  const openOriginalPost = () => {
    void getTransport()
      .openExternalUrl(post.originalURL)
      .catch(() => {
        pushToast({ message: '无法在默认浏览器中打开原帖链接', tone: 'error' });
      });
  };

  const revealLocalVideo = () => {
    void getTransport()
      .revealInExplorer(asset.id)
      .catch(() => {
        pushToast({ message: '无法定位本地视频文件', tone: 'error' });
      });
  };

  const handleReleaseLocalVideo = async () => {
    if (releasingLocalVideo) return;
    setReleasingLocalVideo(true);
    try {
      // Tear down any live HTML5 `<video>` element first so Windows releases the file handle cleanly.
      const activeEl = boundVideoEl ?? inlineVideoEl ?? primaryVideoRef.current;
      if (activeEl) {
        activeEl.pause();
        activeEl.removeAttribute('src');
        try {
          activeEl.load();
        } catch {
          // Ignore in jsdom
        }
      }
      setBoundVideoEl(null);
      setInlineVideoEl(null);
      const report = await releaseBookmarkLocalVideos([asset.id], destination, {
        allowPinned: true,
      });
      if (!report || report.releasedAssetIds.length === 0) {
        setPlayerRemountNonce((n) => n + 1);
      }
    } finally {
      setReleasingLocalVideo(false);
    }
  };

  const handleExtractOne = async (att: SocialMediaAttachment, idx: number) => {
    const key = `${att.id}-${idx}`;
    setExtractingKey(key);
    try {
      const created = await extractSocialAttachment(asset, att, idx, destination);
      if (created) {
        if (created.id === asset.id) {
          setLocalVideoFailedKeys((prev) => ({
            ...prev,
            'video-bookmark-0': false,
            [key]: false,
          }));
          pushToast({
            message: `已下载视频并与当前${platform.noun}合并保存`,
            tone: 'success',
          });
        } else {
          pushToast({
            message: `已提取「${created.title}」并保留${platform.noun}来源`,
            tone: 'success',
          });
        }
      }
    } catch (err) {
      pushToast({
        message: `下载${platform.noun}媒体失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setExtractingKey(null);
    }
  };

  const handleExtractAll = async () => {
    setExtractingKey('__all__');
    try {
      const created = await extractAllSocialAttachments(asset, destination);
      if (created.length > 0) {
        pushToast({
          message: `已提取 ${created.length} 项${platform.noun}媒体为独立素材`,
          tone: 'success',
        });
      }
    } catch (err) {
      pushToast({
        message: `批量提取失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setExtractingKey(null);
    }
  };

  const handleRefreshPost = async () => {
    setRetrying(true);
    try {
      await refreshRichAsset(asset.id);
      setAvatarFailed(false);
      setFailedMediaKeys({});
      setFallbackThumbKeys({});
      setLocalVideoFailedKeys({});
    } catch (err) {
      pushToast({
        message: `重新获取失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setRetrying(false);
    }
  };

  const handleApplyCapturedCover = async (frame: CapturedVideoFrame) => {
    await updateAssetCoverImage(asset.id, frame.imageBase64, frame.timestampSeconds);
  };

  const handleCapturePrimaryInlineVideoCover = async () => {
    if (capturingInlineCover) return;
    setCapturingInlineCover(true);
    try {
      const captured = captureVideoElementFrameJpeg(primaryVideoRef.current);
      if (captured) {
        await updateAssetCoverImage(asset.id, captured.imageBase64, captured.timestampSeconds);
      } else {
        pushToast({ message: '视频尚未就绪，请稍后再截取封面', tone: 'info' });
      }
    } finally {
      setCapturingInlineCover(false);
    }
  };

  const isCinema = previewMode === 'cinema';
  const hasInlineVideoAttachment =
    !useStreamingVideoViewer && attachments.some((a) => a.kind === 'video');
  const containerMaxWidthClass = useStreamingVideoViewer
    ? isCinema
      ? 'max-w-none'
      : 'max-w-[1440px]'
    : hasInlineVideoAttachment
      ? isCinema
        ? 'max-w-[1440px]'
        : 'max-w-[1200px]'
      : isCinema
        ? 'max-w-[1160px]'
        : 'max-w-[960px]';

  return (
    <div
      data-testid="quicklook-social-viewer"
      data-preview-mode={previewMode}
      onClick={(e) => e.stopPropagation()}
      className={[
        'w-full max-h-full mx-auto rounded-[var(--win-radius-dialog)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] shadow-[0_24px_60px_rgba(0,0,0,0.42)] flex flex-col overflow-hidden',
        containerMaxWidthClass,
      ].join(' ')}
    >
      <div
        className={[
          'flex-1 min-h-0 overflow-y-auto charkle-scroll flex flex-col',
          useStreamingVideoViewer
            ? isCinema
              ? 'p-3.5 gap-2.5'
              : 'p-4 gap-3'
            : 'p-5 gap-4',
        ].join(' ')}
      >
        {/* Author Header (single-line compact bar for video bookmarks; full header for social/article posts) */}
        <div className="flex items-center gap-2.5">
          {avatarSrc && !avatarFailed ? (
            <img
              src={avatarSrc}
              alt={post.authorName}
              referrerPolicy="no-referrer"
              onError={() => setAvatarFailed(true)}
              className={[
                'rounded-full object-cover bg-[var(--bg-subtle)] shrink-0',
                useStreamingVideoViewer ? 'h-7 w-7' : 'h-9 w-9',
              ].join(' ')}
            />
          ) : (
            <div
              style={{ backgroundColor: platform.badgeBg }}
              className={[
                'rounded-full text-white flex items-center justify-center font-bold shrink-0',
                useStreamingVideoViewer ? 'h-7 w-7 text-[12px]' : 'h-9 w-9 text-[14px]',
              ].join(' ')}
            >
              {(post.authorName || post.authorHandle.replace(/^@+/, '') || 'X')
                .slice(0, 1)
                .toUpperCase()}
            </div>
          )}

          <div className="min-w-0 flex-1">
            {useStreamingVideoViewer ? (
              <div className="flex items-center gap-1.5 min-w-0 text-[12.5px]">
                <span className="font-semibold text-[var(--text-primary)] truncate">
                  {post.authorName}
                </span>
                {displayHandle && (
                  <span className="text-[12px] text-[var(--text-secondary)] truncate">
                    {displayHandle}
                  </span>
                )}
                {post.publishedAtText && (
                  <span className="text-[11.5px] text-[var(--text-tertiary)] truncate">
                    · {post.publishedAtText}
                  </span>
                )}
              </div>
            ) : (
              <>
                <div className="flex items-center gap-1.5 min-w-0">
                  <span className="text-[14px] font-bold text-[var(--text-primary)] truncate">
                    {post.authorName}
                  </span>
                  {displayHandle && (
                    <span className="text-[12px] text-[var(--text-secondary)] truncate">
                      {displayHandle}
                    </span>
                  )}
                </div>
                {(post.publishedAtText || videoDurationText) && (
                  <div className="flex items-center gap-2 text-[11.5px] text-[var(--text-tertiary)] truncate">
                    {post.publishedAtText && <span className="truncate">{post.publishedAtText}</span>}
                    {videoDurationText && (
                      <span className="shrink-0 charkle-mono charkle-tabular">{videoDurationText}</span>
                    )}
                  </div>
                )}
              </>
            )}
          </div>

          <Tooltip content={platform.openLabel} side="bottom">
            <button
              type="button"
              data-testid="social-platform-badge-btn"
              onClick={openOriginalPost}
              style={{ backgroundColor: platform.badgeBg }}
              className="charkle-pressable px-2.5 py-0.5 rounded-full text-[11px] font-bold text-white border border-white/15 shrink-0 cursor-pointer hover:brightness-105"
            >
              {platform.name}
            </button>
          </Tooltip>
        </div>

        {/* Article / Note Headline (kept for long-form social notes; omitted on video bookmarks since top bar displays full title) */}
        {post.articleTitle && !useStreamingVideoViewer && (
          <h3 className="text-[16.5px] font-bold text-[var(--text-primary)] select-text charkle-heading">
            {post.articleTitle}
          </h3>
        )}

        {/* Bound Local Video OR Zero-Download Inline Streaming Player (YouTube / Bilibili / Douyin Video) */}
        {useStreamingVideoViewer && (
          <div
            data-testid="video-bookmark-stage"
            className="flex flex-col gap-2.5"
          >
            {hasBoundLocalVideo && !localVideoFailedKeys['video-bookmark-0'] ? (
              <>
                <QuickLookBoundLocalVideoView
                  assetId={asset.id}
                  src={boundLocalVideoSrc}
                  poster={videoCoverSrc}
                  testId="bound-local-video-player"
                  previewMode={previewMode}
                  clipAnnotations={getVideoClipAnnotations(asset)}
                  localQualityLabel={
                    asset.pixelWidth > 0 && asset.pixelHeight > 0
                      ? `${formatShortQualityLabel(Math.min(asset.pixelWidth, asset.pixelHeight))} · 本地`
                      : '本地缓存'
                  }
                  fallbackDurationSeconds={post.videoDurationSeconds ?? asset.durationSeconds}
                  onRequestRedownloadQuality={() =>
                    setVideoDownloadTarget({
                      attachment: primaryStreamingVideoAttachment,
                      index: 0,
                    })
                  }
                  onError={() =>
                    setLocalVideoFailedKeys((prev) => ({ ...prev, 'video-bookmark-0': true }))
                  }
                  onSetCoverFrame={handleApplyCapturedCover}
                  onVideoElementChange={setBoundVideoEl}
                />

                <div className="flex items-center justify-between gap-2 flex-wrap">
                  <DropdownMenu
                    side="bottom"
                    align="start"
                    trigger={
                      <button
                        type="button"
                        data-testid="video-bookmark-local-badge"
                        className="charkle-pressable inline-flex items-center gap-1.5 h-7 px-2.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:brightness-95 text-[12px] font-medium text-[var(--accent)] cursor-pointer"
                      >
                        <Checkmark16Regular className="w-3.5 h-3.5 shrink-0" />
                        <span>
                          {asset.pinnedOffline ? '常驻离线' : '本地缓存'}
                          {asset.fileSizeBytes > 0 ? ` ${formatBytes(asset.fileSizeBytes)}` : ''}
                        </span>
                        <ChevronDown12Regular className="w-3 h-3 shrink-0 opacity-80" />
                      </button>
                    }
                  >
                    <MenuItem
                      checked={asset.pinnedOffline}
                      data-testid="video-bookmark-toggle-pin"
                      onSelect={() => {
                        const nextPinned = !asset.pinnedOffline;
                        void updateAssets(
                          { assetIDs: [asset.id], pinnedOffline: nextPinned },
                          destination,
                        ).then(() =>
                          pushToast({
                            message: nextPinned
                              ? '已设为始终保留离线'
                              : '已切换为按需本地缓存',
                            tone: 'info',
                          }),
                        );
                      }}
                    >
                      始终保留离线
                    </MenuItem>
                    <MenuItem
                      icon={<ArrowDownload16Regular className="w-4 h-4" />}
                      data-testid="video-bookmark-redownload-quality"
                      onSelect={() =>
                        setVideoDownloadTarget({
                          attachment: primaryStreamingVideoAttachment,
                          index: 0,
                        })
                      }
                    >
                      切换清晰度 / 重新下载
                    </MenuItem>
                    <MenuItem
                      icon={<FolderOpen16Regular className="w-4 h-4" />}
                      data-testid="video-bookmark-reveal-local"
                      onSelect={revealLocalVideo}
                    >
                      在资源管理器中显示
                    </MenuItem>
                    <MenuSeparator />
                    <MenuItem
                      tone="danger"
                      disabled={releasingLocalVideo}
                      icon={<Cloud16Regular className="w-4 h-4" />}
                      data-testid="video-bookmark-release-local"
                      onSelect={() => void handleReleaseLocalVideo()}
                    >
                      {releasingLocalVideo ? '释放中…' : '释放本地空间'}
                    </MenuItem>
                  </DropdownMenu>

                  <button
                    type="button"
                    onClick={openOriginalPost}
                    className="charkle-pressable win-control-elevation inline-flex items-center gap-1.5 h-7 px-3 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[var(--text-primary)] text-[12px] font-medium cursor-pointer"
                  >
                    <Open16Regular className="w-3.5 h-3.5" />
                    <span>{platform.openLabel}</span>
                  </button>
                </div>
              </>
            ) : (
              <>
                <QuickLookStreamingVideoView
                  assetId={asset.id}
                  playbackKey={`${asset.id}:${post.originalURL}`}
                  coverSrc={videoCoverSrc}
                  fallbackCoverSrc={remoteCoverSrc}
                  coverAlt={post.articleTitle ?? asset.title}
                  durationText={videoDurationText}
                  fallbackDurationSeconds={post.videoDurationSeconds ?? asset.durationSeconds}
                  watchUrl={post.originalURL}
                  openActionLabel={platform.openLabel}
                  previewMode={previewMode}
                  clipAnnotations={getVideoClipAnnotations(asset)}
                  onOpenExternal={openOriginalPost}
                  onSetCoverFrame={handleApplyCapturedCover}
                  onVideoElementChange={setStreamingVideoEl}
                />

                <div className="flex items-center justify-between gap-2 flex-wrap">
                  <span className="text-[11.5px] text-[var(--text-secondary)]">
                    在线播放
                  </span>
                  <button
                    type="button"
                    data-testid="video-bookmark-save-asset"
                    disabled={extractingKey !== null}
                    onClick={() =>
                      setVideoDownloadTarget({
                        attachment: primaryStreamingVideoAttachment,
                        index: 0,
                      })
                    }
                    className="charkle-pressable inline-flex items-center gap-1.5 h-7 px-3 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[12px] font-semibold disabled:opacity-50 cursor-pointer"
                  >
                    <ArrowDownload16Regular className="w-3.5 h-3.5" />
                    <span>下载到本地</span>
                  </button>
                </div>
              </>
            )}

            <VideoClipAnnotationPanel
              asset={asset}
              videoElement={
                hasBoundLocalVideo && !localVideoFailedKeys['video-bookmark-0']
                  ? boundVideoEl
                  : streamingVideoEl
              }
              canCaptureClips={hasBoundLocalVideo && !localVideoFailedKeys['video-bookmark-0']}
              fallbackDurationSeconds={post.videoDurationSeconds ?? asset.durationSeconds}
            />

            {(videoSummaryText || videoOutlineItems.length > 0) && (
              <div
                data-testid="video-bookmark-summary-card"
                className="p-3.5 rounded-[var(--win-radius-card)] bg-[var(--bg-subtle)]/75 border border-[var(--win-stroke-card)] flex flex-col gap-2"
              >
                <div className="text-[12px] font-bold text-[var(--text-primary)]">
                  视频摘要
                </div>
                {videoSummaryText && (
                  <p className="text-[13px] leading-[1.6] text-[var(--text-primary)]/90 whitespace-pre-wrap select-text">
                    {videoSummaryText}
                  </p>
                )}
                {videoOutlineItems.length > 0 && (
                  <div className="flex flex-col gap-1 pt-1 border-t border-[var(--win-stroke-divider)]">
                    <div className="text-[11px] font-semibold text-[var(--text-secondary)]">
                      章节大纲
                    </div>
                    <ul className="flex flex-col gap-1 text-[12.5px] text-[var(--text-primary)]/85 select-text">
                      {videoOutlineItems.map((line, i) => (
                        <li key={i} className="leading-snug">
                          {line}
                        </li>
                      ))}
                    </ul>
                  </div>
                )}
              </div>
            )}
          </div>
        )}

        {/* Body Text */}
        {post.bodyText.trim() && (
          <p className="text-[15px] leading-[1.68] text-[var(--text-primary)] whitespace-pre-wrap select-text charkle-prose">
            {post.bodyText}
          </p>
        )}

        {/* Quoted Post */}
        {post.quotedText && (
          <div className="p-3 rounded-[12px] bg-[var(--bg-subtle)]/70 border border-[var(--border-hairline)] flex flex-col gap-1.5">
            {post.quotedAuthor && (
              <div className="text-[12px] font-semibold text-[var(--text-secondary)]">
                {post.quotedAuthor}
              </div>
            )}
            <p className="text-[13.5px] text-[var(--text-primary)]/85 leading-relaxed whitespace-pre-wrap select-text">
              {post.quotedText}
            </p>
          </div>
        )}

        {/* Embedded Attachments with Independent Extraction (non-streaming social posts & Douyin photo notes) */}
        {!useStreamingVideoViewer && attachments.length > 0 && (
          <div className="flex flex-col gap-2.5">
            {attachments.length > 1 && (
              <div className="flex items-center justify-between gap-2">
                <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
                  {platform.noun}内含 {attachments.length} 个媒体
                </span>
                <button
                  type="button"
                  disabled={extractingKey !== null}
                  onClick={() => void handleExtractAll()}
                  className="charkle-pressable inline-flex items-center gap-1.5 px-2.5 py-1 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:brightness-95 text-[11.5px] font-semibold text-[var(--accent)] disabled:opacity-50 cursor-pointer"
                >
                  <ImageMultiple16Regular className="w-3.5 h-3.5" />
                  <span>
                    {extractingKey === '__all__' ? '正在提取…' : '全部提取为独立素材'}
                  </span>
                </button>
              </div>
            )}

            <div
              className={
                useSingleColumn ? 'grid grid-cols-1 gap-2.5' : 'grid grid-cols-2 gap-2'
              }
            >
              {attachments.map((att, idx) => {
                const isVideoLike = att.kind === 'video' || att.kind === 'gif';
                const extractLabel =
                  att.kind === 'video'
                    ? '提取为单独视频'
                    : att.kind === 'gif'
                      ? '提取为单独动图'
                      : '提取为单独图片';
                const key = `${att.id}-${idx}`;
                const resolvedMediaUrl = resolveSocialMediaUrl(att.url, inTauri);
                const resolvedThumbUrl = resolveSocialMediaUrl(att.thumbnailURL, inTauri);
                const mediaFailed = Boolean(failedMediaKeys[key]);

                if (isVideoLike) {
                  const videoOnlyIndex = attachments
                    .slice(0, idx)
                    .filter((a) => a.kind === 'video' || a.kind === 'gif').length;
                  const totalVideoAttachments = attachments.filter(
                    (a) => a.kind === 'video' || a.kind === 'gif',
                  ).length;
                  const isPrimaryVideoAttachment =
                    firstVideoIdx >= 0 ? idx === firstVideoIdx : idx === 0;
                  const canUseCachedLocalVideo =
                    isPrimaryVideoAttachment &&
                    hasPlayableBoundVideo(asset) &&
                    !localVideoFailedKeys[key];
                  const videoSrc = canUseCachedLocalVideo
                    ? boundLocalVideoSrc
                    : resolvedMediaUrl;

                  return (
                    <div key={key} className="flex flex-col gap-1.5">
                      {mediaFailed ? (
                        <div className="w-full h-[200px] rounded-[var(--win-radius-card)] bg-[var(--bg-subtle)] border border-[var(--win-stroke-card)] flex flex-col items-center justify-center gap-2 text-[12px] text-[var(--text-secondary)]">
                          <VideoClip24Regular className="w-6 h-6 text-[var(--text-tertiary)]" />
                          <span>视频暂时无法在线加载</span>
                          <div className="flex items-center gap-3">
                            <button
                              type="button"
                              disabled={retrying}
                              onClick={() => void handleRefreshPost()}
                              className="inline-flex items-center gap-1 text-[var(--accent)] font-medium hover:underline disabled:opacity-50 cursor-pointer"
                            >
                              <ArrowSync16Regular
                                className={`w-3.5 h-3.5 ${retrying ? 'animate-spin motion-reduce:animate-none' : ''}`}
                              />
                              <span>重试获取</span>
                            </button>
                            <button
                              type="button"
                              onClick={openOriginalPost}
                              className="text-[var(--accent)] font-medium hover:underline cursor-pointer"
                            >
                              {platform.openLabel}
                            </button>
                          </div>
                        </div>
                      ) : (
                        <SocialAttachmentVideo
                          assetId={asset.id}
                          rawUrl={att.url}
                          src={videoSrc}
                          poster={resolvedThumbUrl}
                          attachmentIndex={videoOnlyIndex}
                          attachmentCount={totalVideoAttachments}
                          isPrimaryAttachment={isPrimaryVideoAttachment}
                          isBoundLocal={canUseCachedLocalVideo}
                          previewMode={previewMode}
                          videoElRef={isPrimaryVideoAttachment ? primaryVideoRef : undefined}
                          onVideoElementChange={
                            isPrimaryVideoAttachment ? setInlineVideoEl : undefined
                          }
                          onError={() => {
                            if (canUseCachedLocalVideo && resolvedMediaUrl) {
                              setLocalVideoFailedKeys((prev) => ({ ...prev, [key]: true }));
                            } else {
                              setFailedMediaKeys((prev) => ({ ...prev, [key]: true }));
                            }
                          }}
                        />
                      )}
                      <div className="flex items-center justify-between gap-2 flex-wrap">
                        <span className="inline-flex items-center gap-1 text-[11.5px] font-medium text-[var(--text-secondary)]">
                          {canUseCachedLocalVideo ? (
                            <>
                              <Checkmark16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />
                              <span className="text-[var(--accent)]">已下载本地视频</span>
                            </>
                          ) : (
                            <>
                              <VideoClip16Regular className="w-3.5 h-3.5" />
                              {att.kind === 'gif' ? '动图媒体' : '视频媒体'}
                            </>
                          )}
                        </span>
                        <div className="flex items-center gap-1.5">
                          {isPrimaryVideoAttachment && !mediaFailed && (
                            <button
                              type="button"
                              data-testid="social-video-set-cover-btn"
                              disabled={capturingInlineCover}
                              onClick={() => void handleCapturePrimaryInlineVideoCover()}
                              className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-1 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] text-[11.5px] font-semibold text-[var(--text-primary)] disabled:opacity-50 cursor-pointer"
                            >
                              <Camera16Regular className="w-3.5 h-3.5" />
                              <span>{capturingInlineCover ? '截取中…' : '设当前帧为封面'}</span>
                            </button>
                          )}
                          {canUseCachedLocalVideo ? (
                            <>
                              <button
                                type="button"
                                data-testid="social-video-release-local"
                                disabled={releasingLocalVideo}
                                onClick={() => void handleReleaseLocalVideo()}
                                className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-1 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--danger-soft)] hover:text-[var(--danger)] text-[11.5px] font-semibold text-[var(--text-primary)] disabled:opacity-55 cursor-pointer"
                              >
                                <Cloud16Regular className="w-3.5 h-3.5" />
                                <span>{releasingLocalVideo ? '释放中…' : '释放本地空间'}</span>
                              </button>
                              <button
                                type="button"
                                onClick={revealLocalVideo}
                                className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-1 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] text-[11.5px] font-semibold text-[var(--text-primary)] cursor-pointer"
                              >
                                <FolderOpen16Regular className="w-3.5 h-3.5" />
                                <span>定位本地视频</span>
                              </button>
                            </>
                          ) : (
                            <button
                              type="button"
                              disabled={extractingKey !== null}
                              onClick={() => {
                                if (att.kind === 'video') {
                                  setVideoDownloadTarget({ attachment: att, index: idx });
                                } else {
                                  void handleExtractOne(att, idx);
                                }
                              }}
                              className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-1 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:brightness-95 text-[11.5px] font-semibold text-[var(--accent)] disabled:opacity-50 cursor-pointer"
                            >
                              {att.kind === 'video' ? (
                                <ArrowDownload16Regular className="w-3.5 h-3.5" />
                              ) : (
                                <VideoClip16Regular className="w-3.5 h-3.5" />
                              )}
                              <span>
                                {att.kind === 'video'
                                  ? extractingKey === key
                                    ? '下载中…'
                                    : '下载视频到本地'
                                  : extractingKey === key
                                    ? '提取中…'
                                    : extractLabel}
                              </span>
                            </button>
                          )}
                        </div>
                      </div>
                      {isPrimaryVideoAttachment &&
                        (canUseCachedLocalVideo ||
                          Boolean(asset.richMetadata?.videoClipAnnotations?.length)) && (
                        <VideoClipAnnotationPanel
                          asset={asset}
                          videoElement={canUseCachedLocalVideo && !mediaFailed ? inlineVideoEl : null}
                          canCaptureClips={canUseCachedLocalVideo && !mediaFailed}
                          fallbackDurationSeconds={post.videoDurationSeconds ?? asset.durationSeconds}
                        />
                      )}
                    </div>
                  );
                }

                // Prefer high-res original photo URL, automatically falling back to thumbnailURL on error
                const useThumbFallback = Boolean(fallbackThumbKeys[key]);
                const hasDistinctThumb = Boolean(
                  resolvedThumbUrl && resolvedThumbUrl !== resolvedMediaUrl,
                );
                const photoSrc =
                  useThumbFallback && hasDistinctThumb
                    ? resolvedThumbUrl
                    : resolvedMediaUrl || resolvedThumbUrl;

                return (
                  <div
                    key={key}
                    className={[
                      'relative rounded-[var(--win-radius-card)] overflow-hidden bg-[var(--bg-subtle)]/70 border border-[var(--win-stroke-card)]',
                      isVerticalMultiGrid ? 'aspect-[3/4]' : '',
                    ].join(' ')}
                  >
                    {mediaFailed || !photoSrc ? (
                      <div className="w-full min-h-[180px] h-full flex flex-col items-center justify-center gap-2 p-4 text-center text-[11.5px] text-[var(--text-secondary)]">
                        <ImageOff20Regular className="w-5 h-5 text-[var(--text-tertiary)]" />
                        <span>原图链接已失效或受防盗链限制</span>
                        <button
                          type="button"
                          disabled={retrying}
                          onClick={() => void handleRefreshPost()}
                          className="inline-flex items-center gap-1 text-[var(--accent)] font-medium hover:underline disabled:opacity-50 cursor-pointer"
                        >
                          <ArrowSync16Regular
                            className={`w-3.5 h-3.5 ${retrying ? 'animate-spin motion-reduce:animate-none' : ''}`}
                          />
                          <span>重试获取</span>
                        </button>
                      </div>
                    ) : (
                      <img
                        src={photoSrc}
                        alt=""
                        referrerPolicy="no-referrer"
                        onError={() => {
                          if (!useThumbFallback && hasDistinctThumb) {
                            setFallbackThumbKeys((prev) => ({ ...prev, [key]: true }));
                          } else {
                            setFailedMediaKeys((prev) => ({ ...prev, [key]: true }));
                          }
                        }}
                        className={
                          isVerticalMultiGrid
                            ? 'w-full h-full object-cover'
                            : [
                                'w-full object-contain',
                                attachments.length === 1
                                  ? isVerticalFeed
                                    ? 'max-h-[520px]'
                                    : 'max-h-[420px]'
                                  : 'max-h-[240px]',
                              ].join(' ')
                        }
                      />
                    )}
                    <Tooltip
                      content={`提取为独立素材并保留原${platform.noun}出处`}
                      side="top"
                    >
                      <button
                        type="button"
                        disabled={extractingKey !== null}
                        onClick={() => void handleExtractOne(att, idx)}
                        className="charkle-pressable absolute bottom-2.5 right-2.5 inline-flex items-center gap-1 px-2.5 py-1 rounded-[var(--win-radius-control)] bg-black/75 hover:bg-black/88 text-white text-[11.5px] font-medium disabled:opacity-50 cursor-pointer"
                      >
                        <ImageAdd20Regular className="w-3.5 h-3.5" />
                        <span>{extractingKey === key ? '提取中…' : extractLabel}</span>
                      </button>
                    </Tooltip>
                  </div>
                );
              })}
            </div>
          </div>
        )}

        {/* Media Fetch Failed Banner + Retry CTA */}
        {post.mediaFetchFailed && (
          <div className="flex flex-col items-start gap-2 p-3 rounded-[var(--win-radius-card)] bg-[var(--bg-subtle)]">
            <div className="text-[12px] text-[var(--text-secondary)]">
              媒体暂未保存到本地 ·{' '}
              <button
                type="button"
                onClick={openOriginalPost}
                className="font-medium text-[var(--accent)] hover:underline cursor-pointer"
              >
                前往 {platform.name} 观看
              </button>
            </div>
            <button
              type="button"
              disabled={retrying}
              onClick={() => void handleRefreshPost()}
              className="charkle-pressable inline-flex items-center gap-1.5 px-3 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[12px] font-medium disabled:opacity-50 cursor-pointer"
            >
              <ArrowSync16Regular className={`w-3.5 h-3.5 ${retrying ? 'animate-spin motion-reduce:animate-none' : ''}`} />
              <span>重试获取</span>
            </button>
          </div>
        )}

        {(!useStreamingVideoViewer ||
          post.replyCount != null ||
          post.repostCount != null ||
          post.likeCount != null ||
          post.viewCount != null) && (
          <>
            <div className="h-px bg-[var(--win-stroke-divider)]" />

            {/* Engagement Counts + Refresh + Open Original */}
            <div className="flex items-center gap-4 flex-wrap text-[12.5px] charkle-tabular">
              {post.replyCount != null && (
                <span className="inline-flex items-baseline gap-1">
                  <strong className="font-bold text-[var(--text-primary)]">
                    {post.replyCount.toLocaleString()}
                  </strong>
                  <span className="text-[var(--text-secondary)]">replies</span>
                </span>
              )}
              {post.repostCount != null && (
                <span className="inline-flex items-baseline gap-1">
                  <strong className="font-bold text-[var(--text-primary)]">
                    {post.repostCount.toLocaleString()}
                  </strong>
                  <span className="text-[var(--text-secondary)]">reposts</span>
                </span>
              )}
              {post.likeCount != null && (
                <span className="inline-flex items-baseline gap-1">
                  <strong className="font-bold text-[var(--text-primary)]">
                    {post.likeCount.toLocaleString()}
                  </strong>
                  <span className="text-[var(--text-secondary)]">likes</span>
                </span>
              )}
              {post.viewCount != null && (
                <span className="inline-flex items-baseline gap-1">
                  <strong className="font-bold text-[var(--text-primary)]">
                    {post.viewCount.toLocaleString()}
                  </strong>
                  <span className="text-[var(--text-secondary)]">views</span>
                </span>
              )}

              {!useStreamingVideoViewer && (
                <>
                  <span className="flex-1" />

                  <Tooltip content={`重新解析${platform.noun}正文与图片`} side="top">
                    <button
                      type="button"
                      disabled={retrying}
                      onClick={() => void handleRefreshPost()}
                      className="inline-flex items-center gap-1 text-[12px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] disabled:opacity-50 cursor-pointer"
                    >
                      <ArrowSync16Regular className={`w-3.5 h-3.5 ${retrying ? 'animate-spin motion-reduce:animate-none' : ''}`} />
                      <span>{retrying ? '解析中…' : '刷新解析'}</span>
                    </button>
                  </Tooltip>

                  <button
                    type="button"
                    onClick={openOriginalPost}
                    className="inline-flex items-center gap-1 text-[12.5px] font-semibold text-[var(--accent)] hover:underline cursor-pointer"
                  >
                    <span>{platform.openLabel}</span>
                    <Open16Regular className="w-3.5 h-3.5" />
                  </button>
                </>
              )}
            </div>
          </>
        )}
      </div>

      <VideoDownloadModal
        open={videoDownloadTarget !== null}
        asset={asset}
        attachment={videoDownloadTarget?.attachment ?? null}
        attachmentIndex={videoDownloadTarget?.index ?? 0}
        mode="social"
        onClose={() => setVideoDownloadTarget(null)}
        onDownloaded={(created, chosenOption) => {
          const qualityNote = chosenOption ? `（${chosenOption.label}）` : '';
          if (created.id === asset.id) {
            const targetKey = videoDownloadTarget
              ? `${videoDownloadTarget.attachment.id}-${videoDownloadTarget.index}`
              : null;
            setLocalVideoFailedKeys((prev) => ({
              ...prev,
              'video-bookmark-0': false,
              ...(targetKey ? { [targetKey]: false } : {}),
            }));
            setPlayerRemountNonce((n) => n + 1);
            pushToast({
              message: `已下载视频并与当前${platform.noun}合并保存${qualityNote}`,
              tone: 'success',
            });
          } else {
            pushToast({
              message: `已提取「${created.title}」并保留${platform.noun}来源${qualityNote}`,
              tone: 'success',
            });
          }
        }}
      />
    </div>
  );
};
