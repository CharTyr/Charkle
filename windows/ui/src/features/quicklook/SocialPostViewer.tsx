import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  ArrowDownload16Regular,
  ArrowSync16Regular,
  Camera16Regular,
  Checkmark16Regular,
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
import { formatBytes } from '../../design-system';
import {
  getEffectiveSocialAttachments,
  useCoordinatorStore,
  useLibraryStore,
} from '../../stores';
import {
  formatSocialDisplayHandle,
  formatVideoDurationText,
  hasPlayableBoundVideo,
  isVerticalSocialFeedPlatform,
  isVideoSocialPlatform,
  isZeroDownloadVideoBookmark,
  resolveSocialMediaUrl,
  type AssetRecord,
  type QuickLookPreviewMode,
  type SocialMediaAttachment,
} from '../../types/domain';
import {
  QuickLookBoundLocalVideoView,
  QuickLookStreamingVideoView,
  captureVideoElementFrameJpeg,
  type CapturedVideoFrame,
} from './QuickLookStreamingVideoView';
import { VideoClipAnnotationPanel } from './VideoClipAnnotationPanel';
import { VideoDownloadModal } from '../video/VideoDownloadModal';

export interface SocialPostViewerProps {
  asset: AssetRecord;
  previewMode?: QuickLookPreviewMode;
}

const SocialAttachmentVideo: React.FC<{
  src?: string;
  poster?: string;
  previewMode?: QuickLookPreviewMode;
  onError: () => void;
  videoElRef?: React.MutableRefObject<HTMLVideoElement | null>;
  onVideoElementChange?: (video: HTMLVideoElement | null) => void;
}> = ({ src, poster, previewMode = 'fillLeft', onError, videoElRef, onVideoElementChange }) => {
  const autoPlayVideo = useCoordinatorStore((s) => s.quickLookPreviewPrefs.autoPlayVideo);
  const localRef = useRef<HTMLVideoElement | null>(null);
  const videoElRefHolder = useRef(videoElRef);
  videoElRefHolder.current = videoElRef;
  const onVideoElementChangeRef = useRef(onVideoElementChange);
  onVideoElementChangeRef.current = onVideoElementChange;

  const handleVideoRef = useCallback((node: HTMLVideoElement | null) => {
    localRef.current = node;
    if (videoElRefHolder.current) {
      videoElRefHolder.current.current = node;
    }
    onVideoElementChangeRef.current?.(node);
  }, []);

  useEffect(() => {
    const el = localRef.current;
    if (el) {
      onVideoElementChangeRef.current?.(el);
    }
    return () => {
      if (el) {
        try {
          el.pause();
        } catch {
          // Ignore in jsdom
        }
        el.removeAttribute('src');
        try {
          el.load();
        } catch {
          // Ignore in jsdom
        }
      }
      onVideoElementChangeRef.current?.(null);
    };
  }, [src]);

  return (
    <video
      ref={handleVideoRef}
      src={src}
      poster={poster}
      crossOrigin="anonymous"
      controls
      preload="metadata"
      autoPlay={autoPlayVideo}
      playsInline
      onError={onError}
      className={[
        'w-full rounded-[var(--win-radius-card)] bg-black border border-[var(--border-hairline)]',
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
  const updateAssetCoverImage = useLibraryStore((s) => s.updateAssetCoverImage);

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
  const [boundVideoEl, setBoundVideoEl] = useState<HTMLVideoElement | null>(null);
  const [inlineVideoEl, setInlineVideoEl] = useState<HTMLVideoElement | null>(null);
  const primaryVideoRef = useRef<HTMLVideoElement | null>(null);

  useEffect(() => {
    setAvatarFailed(false);
    setFailedMediaKeys({});
    setFallbackThumbKeys({});
    setLocalVideoFailedKeys({});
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
  const videoCoverSrc =
    resolveSocialMediaUrl(
      attachments[0]?.thumbnailURL ||
        post.mediaThumbnailURLs?.[0] ||
        post.mediaURLs?.[0],
      inTauri,
    ) || getTransport().thumbnailUrl(asset.id, 'preview1400');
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
      await releaseBookmarkLocalVideos([asset.id], destination, { allowPinned: true });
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
        {/* Author Header (compact inline title in Cinema video mode to maximize video height) */}
        <div className="flex items-center gap-3">
          {avatarSrc && !avatarFailed ? (
            <img
              src={avatarSrc}
              alt={post.authorName}
              referrerPolicy="no-referrer"
              onError={() => setAvatarFailed(true)}
              className={[
                'rounded-full object-cover bg-[var(--bg-subtle)] shrink-0',
                useStreamingVideoViewer && isCinema ? 'h-8 w-8' : 'h-9 w-9',
              ].join(' ')}
            />
          ) : (
            <div
              style={{ backgroundColor: platform.badgeBg }}
              className={[
                'rounded-full text-white flex items-center justify-center font-bold shrink-0',
                useStreamingVideoViewer && isCinema
                  ? 'h-8 w-8 text-[13px]'
                  : 'h-9 w-9 text-[14px]',
              ].join(' ')}
            >
              {(post.authorName || post.authorHandle.replace(/^@+/, '') || 'X')
                .slice(0, 1)
                .toUpperCase()}
            </div>
          )}

          <div className="min-w-0 flex-1">
            {useStreamingVideoViewer && isCinema && post.articleTitle ? (
              <div className="flex items-baseline gap-2.5 min-w-0">
                <h3 className="text-[15.5px] font-bold text-[var(--text-primary)] truncate select-text charkle-heading">
                  {post.articleTitle}
                </h3>
                <span className="text-[12px] text-[var(--text-secondary)] truncate shrink-0 max-w-[32%]">
                  {post.authorName}
                  {displayHandle ? ` · ${displayHandle}` : ''}
                </span>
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
                {(post.publishedAtText || (videoDurationText && !useStreamingVideoViewer)) && (
                  <div className="flex items-center gap-2 text-[11.5px] text-[var(--text-tertiary)] truncate">
                    {post.publishedAtText && <span className="truncate">{post.publishedAtText}</span>}
                    {videoDurationText && !useStreamingVideoViewer && (
                      <span className="shrink-0 charkle-mono charkle-tabular">{videoDurationText}</span>
                    )}
                  </div>
                )}
              </>
            )}
          </div>

          <span
            style={{ backgroundColor: platform.badgeBg }}
            className="px-2.5 py-1 rounded-full text-[11px] font-bold text-white border border-white/15 shrink-0"
          >
            {platform.name}
          </span>
        </div>

        {/* Article / Note / Video Headline */}
        {post.articleTitle && !(useStreamingVideoViewer && isCinema) && (
          <h3 className="text-[16.5px] font-bold text-[var(--text-primary)] select-text charkle-heading">
            {post.articleTitle}
          </h3>
        )}

        {/* Bound Local Video OR Zero-Download Inline Streaming Player (YouTube / Bilibili / Douyin Video) */}
        {useStreamingVideoViewer && (
          <div
            data-testid="video-bookmark-stage"
            className="flex flex-col gap-3"
          >
            {hasBoundLocalVideo && !localVideoFailedKeys['video-bookmark-0'] ? (
              <>
                <QuickLookBoundLocalVideoView
                  src={getTransport().originalUrl(asset.id)}
                  poster={videoCoverSrc}
                  testId="bound-local-video-player"
                  previewMode={previewMode}
                  onError={() =>
                    setLocalVideoFailedKeys((prev) => ({ ...prev, 'video-bookmark-0': true }))
                  }
                  onSetCoverFrame={handleApplyCapturedCover}
                  onVideoElementChange={setBoundVideoEl}
                />

                <div className="flex items-center justify-between gap-2 flex-wrap">
                  <span
                    data-testid="video-bookmark-local-badge"
                    className="inline-flex items-center gap-1.5 text-[11.5px] font-medium text-[var(--accent)]"
                  >
                    <Checkmark16Regular className="w-3.5 h-3.5 shrink-0" />
                    <span>
                      已下载本地视频
                      {asset.fileSizeBytes > 0 ? `（${formatBytes(asset.fileSizeBytes)}）` : ''}
                      · {asset.pinnedOffline ? '已常驻本地' : '临时缓存'}，已与来源网站合并
                    </span>
                  </span>
                  <div className="flex items-center gap-1.5 flex-wrap">
                    <button
                      type="button"
                      data-testid="video-bookmark-release-local"
                      disabled={releasingLocalVideo}
                      title="删除本地视频文件并释放磁盘空间，保留封面、笔记、标签与片段标注，可随时在线播放或重新下载"
                      onClick={() => void handleReleaseLocalVideo()}
                      className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--danger-soft)] hover:text-[var(--danger)] text-[var(--text-primary)] text-[12px] font-medium disabled:opacity-55 cursor-pointer"
                    >
                      <Cloud16Regular className="w-3.5 h-3.5" />
                      <span>{releasingLocalVideo ? '释放中…' : '释放本地空间'}</span>
                    </button>
                    <button
                      type="button"
                      data-testid="video-bookmark-redownload-quality"
                      onClick={() =>
                        setVideoDownloadTarget({
                          attachment: primaryStreamingVideoAttachment,
                          index: 0,
                        })
                      }
                      className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] text-[12px] font-medium cursor-pointer"
                    >
                      <ArrowDownload16Regular className="w-3.5 h-3.5" />
                      <span>切换清晰度</span>
                    </button>
                    <button
                      type="button"
                      data-testid="video-bookmark-reveal-local"
                      onClick={revealLocalVideo}
                      className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] text-[12px] font-medium cursor-pointer"
                    >
                      <FolderOpen16Regular className="w-3.5 h-3.5" />
                      <span>在资源管理器中显示</span>
                    </button>
                    <button
                      type="button"
                      onClick={openOriginalPost}
                      className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] text-[12px] font-medium cursor-pointer"
                    >
                      <Open16Regular className="w-3.5 h-3.5" />
                      <span>{platform.openLabel}</span>
                    </button>
                  </div>
                </div>
              </>
            ) : (
              <>
                <QuickLookStreamingVideoView
                  assetId={asset.id}
                  playbackKey={`${asset.id}:${post.originalURL}`}
                  coverSrc={videoCoverSrc}
                  coverAlt={post.articleTitle ?? asset.title}
                  durationText={videoDurationText}
                  watchUrl={post.originalURL}
                  openActionLabel={platform.openLabel}
                  previewMode={previewMode}
                  onOpenExternal={openOriginalPost}
                  onSetCoverFrame={handleApplyCapturedCover}
                />

                <div className="flex items-center justify-between gap-2 flex-wrap">
                  <span className="text-[11.5px] text-[var(--text-secondary)]">
                    在线流式播放（按需下载，默认作为临时缓存随时可释放空间）
                  </span>
                  <div className="flex items-center gap-2">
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
                      className="charkle-pressable inline-flex items-center gap-1.5 px-3 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[12px] font-semibold disabled:opacity-50 cursor-pointer"
                    >
                      <ArrowDownload16Regular className="w-3.5 h-3.5" />
                      <span>下载视频到本地</span>
                    </button>
                    <button
                      type="button"
                      onClick={openOriginalPost}
                      className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] text-[12px] font-medium cursor-pointer"
                    >
                      <Open16Regular className="w-3.5 h-3.5" />
                      <span>{platform.openLabel}</span>
                    </button>
                  </div>
                </div>
              </>
            )}

            <VideoClipAnnotationPanel
              asset={asset}
              videoElement={
                hasBoundLocalVideo && !localVideoFailedKeys['video-bookmark-0']
                  ? boundVideoEl
                  : null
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
                  const canUseCachedLocalVideo =
                    idx === 0 &&
                    asset.isLocalOriginalCached &&
                    /\.(mp4|mov|webm|m4v)$/i.test(asset.fileName) &&
                    !localVideoFailedKeys[key];
                  const videoSrc = canUseCachedLocalVideo
                    ? getTransport().originalUrl(asset.id)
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
                          src={videoSrc}
                          poster={resolvedThumbUrl}
                          previewMode={previewMode}
                          videoElRef={idx === 0 ? primaryVideoRef : undefined}
                          onVideoElementChange={idx === 0 ? setInlineVideoEl : undefined}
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
                          {idx === 0 && !mediaFailed && (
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
                      {idx === 0 && (canUseCachedLocalVideo || Boolean(asset.richMetadata?.videoClipAnnotations?.length)) && (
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
                    <button
                      type="button"
                      disabled={extractingKey !== null}
                      title={`将此媒体提取为独立素材，并自动在备注和来源链接中保留原${platform.noun}出处`}
                      onClick={() => void handleExtractOne(att, idx)}
                      className="charkle-pressable absolute bottom-2.5 right-2.5 inline-flex items-center gap-1 px-2.5 py-1 rounded-[var(--win-radius-control)] bg-black/75 hover:bg-black/88 text-white text-[11.5px] font-medium disabled:opacity-50 cursor-pointer"
                    >
                      <ImageAdd20Regular className="w-3.5 h-3.5" />
                      <span>{extractingKey === key ? '提取中…' : extractLabel}</span>
                    </button>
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

          <span className="flex-1" />

          <button
            type="button"
            disabled={retrying}
            title={`重新解析${platform.noun}正文与图片`}
            onClick={() => void handleRefreshPost()}
            className="inline-flex items-center gap-1 text-[12px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] disabled:opacity-50 cursor-pointer"
          >
            <ArrowSync16Regular className={`w-3.5 h-3.5 ${retrying ? 'animate-spin motion-reduce:animate-none' : ''}`} />
            <span>{retrying ? '解析中…' : '刷新解析'}</span>
          </button>

          <button
            type="button"
            onClick={openOriginalPost}
            className="inline-flex items-center gap-1 text-[12.5px] font-semibold text-[var(--accent)] hover:underline cursor-pointer"
          >
            <span>{platform.openLabel}</span>
            <Open16Regular className="w-3.5 h-3.5" />
          </button>
        </div>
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
            setLocalVideoFailedKeys((prev) => ({
              ...prev,
              'video-bookmark-0': false,
            }));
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
