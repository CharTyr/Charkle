import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  ArrowDownload16Regular,
  ArrowSync16Regular,
  CheckmarkCircle16Filled,
  LockClosed16Regular,
  Person16Regular,
  ShieldCheckmark16Regular,
  VideoClip16Regular,
  Warning16Regular,
  Wrench16Regular,
} from '@fluentui/react-icons';
import { getTransport, isTauriRuntime } from '../../api/transport';
import { Button, ModalShell, SegmentedControl, formatBytes } from '../../design-system';
import { useCoordinatorStore, useLibraryStore } from '../../stores';
import {
  formatVideoDurationText,
  loadPreferredVideoResolution,
  resolveSocialMediaUrl,
  type AssetRecord,
  type SocialMediaAttachment,
  type VideoAuthPlatform,
  type VideoDownloadPreference,
  type VideoDownloadProbeResult,
  type VideoDownloadStoragePolicy,
  type VideoPreferredResolutionPreset,
  type VideoQualityOption,
  type VideoToolInstallProgress,
} from '../../types/domain';

export interface VideoDownloadModalProps {
  open: boolean;
  asset: AssetRecord | null;
  attachment: SocialMediaAttachment | null;
  attachmentIndex: number;
  mode: 'social' | 'web';
  onClose: () => void;
  onDownloaded?: (result: AssetRecord, chosenOption: VideoQualityOption | null) => void;
}

const PLATFORM_STYLE: Record<VideoAuthPlatform, { label: string; bg: string }> = {
  bilibili: { label: 'Bilibili', bg: '#FB7299' },
  youtube: { label: 'YouTube', bg: '#FF0033' },
  douyin: { label: '抖音', bg: '#161823' },
};

function inferInitialVideoPlatform(
  asset: AssetRecord | null,
  attachment: SocialMediaAttachment | null,
): VideoAuthPlatform | null {
  const postPlatform = asset?.richMetadata?.socialPost?.platform;
  if (postPlatform === 'bilibili') return 'bilibili';
  if (postPlatform === 'youtube') return 'youtube';
  if (postPlatform === 'douyin') return 'douyin';
  const rawUrl = (
    asset?.richMetadata?.socialPost?.originalURL ??
    asset?.sourceURL ??
    attachment?.url ??
    ''
  ).toLowerCase();
  if (rawUrl.includes('bilibili.com') || rawUrl.includes('b23.tv')) return 'bilibili';
  if (rawUrl.includes('youtube.com') || rawUrl.includes('youtu.be')) return 'youtube';
  if (rawUrl.includes('douyin.com') || rawUrl.includes('iesdouyin.com')) return 'douyin';
  return null;
}

function pickInitialOptionId(
  probe: VideoDownloadProbeResult,
  preset: VideoPreferredResolutionPreset,
  previousId?: string | null,
): string | null {
  if (probe.options.length === 0) return null;

  // Preserve the user's explicit selection if it just became unlocked after login/tool install.
  if (previousId) {
    const prev = probe.options.find((o) => o.id === previousId);
    if (prev && !prev.requiresLogin && !prev.requiresVip) {
      return prev.id;
    }
  }

  const readyOptions = probe.options.filter(
    (o) =>
      !o.requiresLogin &&
      !o.requiresVip &&
      (!o.requiresFfmpeg || probe.toolchain.ffmpegInstalled) &&
      (!o.requiresYtDlp || probe.toolchain.ytDlpInstalled),
  );
  const unlockedOptions = probe.options.filter((o) => !o.requiresLogin && !o.requiresVip);
  const pool =
    readyOptions.length > 0
      ? readyOptions
      : unlockedOptions.length > 0
        ? unlockedOptions
        : probe.options;

  if (preset !== 'highest') {
    const cap = Number(preset);
    const matching = pool.find((o) => o.height <= cap);
    if (matching) return matching.id;
  }

  if (readyOptions.length > 0) return readyOptions[0].id;
  if (probe.recommendedOptionId) return probe.recommendedOptionId;
  return pool[0]?.id ?? probe.options[0].id;
}

function optionNeedsToolchain(
  option: VideoQualityOption | null,
  probe: VideoDownloadProbeResult | null,
): boolean {
  if (!option || !probe) return false;
  return (
    (option.requiresFfmpeg && !probe.toolchain.ffmpegInstalled) ||
    (option.requiresYtDlp && !probe.toolchain.ytDlpInstalled)
  );
}

/**
 * Fluent 2 Desktop resolution selector & platform login guidance dialog:
 * - Auto-probes available qualities (`4K / 2K / 1080P60 / 1080P / 720P / 480P`), live login
 *   account status, and local high-res toolchain (`yt-dlp` + `FFmpeg`).
 * - Guides unauthenticated users into the official WebView2 platform login window and
 *   automatically re-probes unlocked high resolutions once login finishes.
 * - Offers one-click verified installation of `yt-dlp` + `FFmpeg` when DASH muxing is needed.
 */
export const VideoDownloadModal: React.FC<VideoDownloadModalProps> = ({
  open,
  asset,
  attachment,
  attachmentIndex,
  mode,
  onClose,
  onDownloaded,
}) => {
  const destination = useCoordinatorStore((s) => s.destination);
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const defaultStoragePolicy = useCoordinatorStore((s) => s.videoDownloadStoragePolicy);
  const extractSocialAttachment = useLibraryStore((s) => s.extractSocialAttachment);
  const extractWebAttachment = useLibraryStore((s) => s.extractWebAttachment);

  const [probe, setProbe] = useState<VideoDownloadProbeResult | null>(null);
  const [loading, setLoading] = useState(false);
  const [probeError, setProbeError] = useState<string | null>(null);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [storagePolicy, setStoragePolicy] =
    useState<VideoDownloadStoragePolicy>(defaultStoragePolicy);
  const [waitingForLogin, setWaitingForLogin] = useState(false);
  const [checkingAuth, setCheckingAuth] = useState(false);
  const [signingOut, setSigningOut] = useState(false);
  const [installingTools, setInstallingTools] = useState(false);
  const [installProgress, setInstallProgress] = useState<VideoToolInstallProgress | null>(null);
  const [downloading, setDownloading] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);

  const assetId = asset?.id ?? null;
  const attachmentUrl = attachment?.url ?? null;
  const initialPlatform = useMemo(
    () => inferInitialVideoPlatform(asset, attachment),
    [asset, attachment],
  );

  const selectedIdRef = useRef<string | null>(null);
  selectedIdRef.current = selectedId;
  const activePlatformRef = useRef<VideoAuthPlatform | null>(null);
  activePlatformRef.current = probe?.platform ?? initialPlatform;
  const mountedRef = useRef(true);
  const isOpenRef = useRef(open);
  isOpenRef.current = open;
  const probeSeqRef = useRef(0);
  const suppressAuthEventProbeRef = useRef(false);
  const lastInitKeyRef = useRef<string | null>(null);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const runProbe = useCallback(
    async (
      preserveSelection = false,
    ): Promise<{
      probe: VideoDownloadProbeResult;
      selectedOption: VideoQualityOption | null;
    } | null> => {
      if (!assetId || !attachmentUrl) return null;
      const seq = ++probeSeqRef.current;
      setLoading(true);
      setProbeError(null);
      try {
        const result = await getTransport().probeVideoDownloadOptions(assetId, attachmentUrl);
        if (!mountedRef.current || !isOpenRef.current || seq !== probeSeqRef.current) {
          return null;
        }
        setProbe(result);
        const preset = loadPreferredVideoResolution();
        const nextSelected = pickInitialOptionId(
          result,
          preset,
          preserveSelection ? selectedIdRef.current : null,
        );
        setSelectedId(nextSelected);
        const nextOption =
          result.options.find((o) => o.id === nextSelected) ?? result.options[0] ?? null;
        return { probe: result, selectedOption: nextOption };
      } catch (err) {
        if (!mountedRef.current || !isOpenRef.current || seq !== probeSeqRef.current) {
          return null;
        }
        setProbeError(err instanceof Error ? err.message : '探测视频清晰度失败，请稍后重试。');
        return null;
      } finally {
        if (mountedRef.current && seq === probeSeqRef.current) {
          setLoading(false);
        }
      }
    },
    [assetId, attachmentUrl],
  );

  useEffect(() => {
    if (!open || !assetId || !attachmentUrl) {
      probeSeqRef.current += 1;
      lastInitKeyRef.current = null;
      setProbe(null);
      setSelectedId(null);
      setProbeError(null);
      setActionError(null);
      setWaitingForLogin(false);
      setInstallProgress(null);
      return;
    }
    const initKey = `${assetId}:${attachmentUrl}`;
    if (lastInitKeyRef.current !== initKey) {
      lastInitKeyRef.current = initKey;
      setStoragePolicy(useCoordinatorStore.getState().videoDownloadStoragePolicy);
      void runProbe(false);
    }
  }, [open, assetId, attachmentUrl, runProbe]);

  useEffect(() => {
    if (!open) return;
    let active = true;
    let unsub: (() => void) | null = null;
    void getTransport()
      .subscribeEvents({
        onVideoAuthChanged: (evt) => {
          if (!active) return;
          if (activePlatformRef.current && evt.platform !== activePlatformRef.current) return;
          setWaitingForLogin(false);
          if (suppressAuthEventProbeRef.current) return;
          if (evt.status.signedIn) {
            pushToast({
              message: `已登录 ${PLATFORM_STYLE[evt.platform].label}，正在刷新高清清晰度…`,
              tone: 'success',
            });
          }
          void runProbe(true);
        },
        onVideoToolsInstallProgress: (progress) => {
          if (!active) return;
          setInstallProgress(progress);
        },
      })
      .then((fn) => {
        if (!active) {
          fn();
        } else {
          unsub = fn;
        }
      })
      .catch(() => {});

    return () => {
      active = false;
      unsub?.();
    };
  }, [open, pushToast, runProbe]);

  const selectedOption = useMemo(
    () => probe?.options.find((o) => o.id === selectedId) ?? probe?.options[0] ?? null,
    [probe, selectedId],
  );

  const selectedNeedsLogin = Boolean(selectedOption?.requiresLogin && probe?.platform);
  const selectedNeedsVip = Boolean(selectedOption?.requiresVip && !selectedNeedsLogin);
  const selectedNeedsTools = optionNeedsToolchain(selectedOption, probe);
  const platformStyle = probe?.platform ? PLATFORM_STYLE[probe.platform] : null;
  const inTauri = isTauriRuntime();
  const accountAvatarSrc = resolveSocialMediaUrl(probe?.account?.avatarUrl, inTauri);

  const handleOpenLogin = async (clearExisting = false) => {
    if (!probe?.platform) return;
    setActionError(null);
    setWaitingForLogin(true);
    try {
      await getTransport().videoAuthOpenLogin(probe.platform, clearExisting);
    } catch (err) {
      if (mountedRef.current) {
        setWaitingForLogin(false);
        setActionError(err instanceof Error ? err.message : '无法打开平台登录窗口。');
      }
    }
  };

  const handleCheckAuth = async () => {
    if (!probe?.platform || checkingAuth || downloading || installingTools) return;
    const platform = probe.platform;
    setCheckingAuth(true);
    setActionError(null);
    suppressAuthEventProbeRef.current = true;
    try {
      const status = await getTransport().videoAuthCheckSession(platform);
      if (!mountedRef.current || !isOpenRef.current) return;
      if (status.signedIn) {
        setWaitingForLogin(false);
        pushToast({
          message: `已检测到 ${PLATFORM_STYLE[platform].label} 登录态，正在更新高清选项`,
          tone: 'success',
        });
      } else {
        pushToast({
          message: '尚未检测到登录成功，请在登录窗口完成登录后重试',
          tone: 'info',
        });
      }
      await runProbe(true);
    } catch (err) {
      if (mountedRef.current) {
        setActionError(err instanceof Error ? err.message : '刷新登录状态失败。');
      }
    } finally {
      suppressAuthEventProbeRef.current = false;
      if (mountedRef.current) {
        setCheckingAuth(false);
      }
    }
  };

  const handleSignOut = async () => {
    if (!probe?.platform || signingOut || downloading || installingTools) return;
    const platform = probe.platform;
    setSigningOut(true);
    setActionError(null);
    suppressAuthEventProbeRef.current = true;
    try {
      await getTransport().videoAuthSignOut(platform);
      if (!mountedRef.current || !isOpenRef.current) return;
      setWaitingForLogin(false);
      pushToast({
        message: `已退出 ${PLATFORM_STYLE[platform].label} 登录`,
        tone: 'info',
      });
      await runProbe(false);
    } catch (err) {
      if (mountedRef.current) {
        setActionError(err instanceof Error ? err.message : '退出登录失败。');
      }
    } finally {
      suppressAuthEventProbeRef.current = false;
      if (mountedRef.current) {
        setSigningOut(false);
      }
    }
  };

  const handleInstallTools = async (): Promise<{
    probe: VideoDownloadProbeResult;
    selectedOption: VideoQualityOption | null;
  } | null> => {
    if (installingTools) return null;
    setInstallingTools(true);
    setActionError(null);
    setInstallProgress({
      tool: 'yt-dlp',
      phase: 'checking',
      message: '正在准备安装高清下载组件…',
      downloadedBytes: 0,
      totalBytes: 0,
      fraction: 0.05,
    });
    try {
      await getTransport().installVideoDownloadTools(false);
      if (!mountedRef.current) return null;
      pushToast({
        message: '高清下载组件（yt-dlp + FFmpeg）已安装就绪',
        tone: 'success',
      });
      if (!isOpenRef.current) return null;
      return await runProbe(true);
    } catch (err) {
      const msg = err instanceof Error ? err.message : '安装高清下载组件失败。';
      if (mountedRef.current) {
        setActionError(msg);
      }
      pushToast({ message: msg, tone: 'error' });
      return null;
    } finally {
      if (mountedRef.current) {
        setInstallingTools(false);
        setInstallProgress(null);
      }
    }
  };

  const executeDownload = async (option: VideoQualityOption | null) => {
    if (!asset || !attachment || downloading) return;
    setDownloading(true);
    setActionError(null);
    const pinOffline = storagePolicy === 'pinnedOffline';
    const pref: VideoDownloadPreference | null = option
      ? {
          qualityId: option.id,
          maxHeight: option.height,
          formatSelector: option.formatSelector ?? null,
          bilibiliQn: option.bilibiliQn ?? null,
          pinOffline,
        }
      : {
          pinOffline,
        };

    try {
      const result =
        mode === 'social'
          ? await extractSocialAttachment(asset, attachment, attachmentIndex, destination, pref, {
              rethrow: true,
              silentToast: true,
            })
          : await extractWebAttachment(asset, attachment, attachmentIndex, destination, pref, {
              rethrow: true,
              silentToast: true,
            });
      if (!mountedRef.current) return;
      if (result) {
        onDownloaded?.(result, option);
        onClose();
      } else {
        setActionError('视频下载未能完成，请检查登录状态或尝试切换其他清晰度。');
      }
    } catch (err) {
      if (mountedRef.current) {
        setActionError(err instanceof Error ? err.message : '视频下载失败，请稍后重试。');
      }
    } finally {
      if (mountedRef.current) {
        setDownloading(false);
      }
    }
  };

  const handlePrimaryAction = async () => {
    if (selectedNeedsLogin || selectedNeedsVip) {
      await handleOpenLogin(selectedNeedsVip || Boolean(probe?.account?.signedIn));
      return;
    }
    let optionToDownload = selectedOption;
    if (selectedNeedsTools) {
      const refreshed = await handleInstallTools();
      if (!refreshed || !mountedRef.current || !isOpenRef.current) return;
      optionToDownload = refreshed.selectedOption;
    }
    if (!mountedRef.current || !isOpenRef.current) return;
    await executeDownload(optionToDownload);
  };

  const durationText = formatVideoDurationText(
    probe?.durationSeconds ?? asset?.durationSeconds ?? null,
  );

  const primaryCtaLabel = (() => {
    if (downloading) return '正在下载并合并视频…';
    if (installingTools) return '正在安装高清组件…';
    if (selectedNeedsLogin && platformStyle) {
      return `登录 ${platformStyle.label} 并解锁`;
    }
    if (selectedNeedsVip && platformStyle) {
      return `切换大会员账号`;
    }
    if (selectedNeedsTools) {
      return '安装组件并下载';
    }
    if (selectedOption) {
      return `开始下载 · ${selectedOption.label}`;
    }
    return '开始下载视频';
  })();

  return (
    <ModalShell
      open={open}
      onClose={() => {
        if (downloading || installingTools) return;
        onClose();
      }}
      hideCloseButton={downloading || installingTools}
      closeOnBackdrop={!downloading && !installingTools}
      closeOnEscape={!downloading && !installingTools}
      zIndexBase={175}
      width="md"
      title={
        <span className="inline-flex items-center gap-2">
          <VideoClip16Regular className="w-4 h-4 text-[var(--accent)] shrink-0" />
          <span>选择下载清晰度</span>
          {platformStyle && (
            <span
              style={{ backgroundColor: platformStyle.bg }}
              className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] text-[10px] font-semibold text-white shrink-0"
            >
              {platformStyle.label}
            </span>
          )}
        </span>
      }
      subtitle={
        <span className="inline-flex items-center gap-1.5 min-w-0">
          <span className="truncate">{probe?.title || asset?.title || '视频素材'}</span>
          {durationText && (
            <span className="shrink-0 charkle-mono charkle-tabular text-[var(--text-tertiary)]">
              · {durationText}
            </span>
          )}
        </span>
      }
      footer={
        <div className="w-full flex items-center justify-between gap-3">
          <span className="text-[11.5px] text-[var(--text-secondary)] truncate">
            {downloading
              ? '下载完成后将自动合并保存至当前来源书签'
              : storagePolicy === 'temporaryCache'
                ? '将以临时缓存保存，随时可在详情页或设置中一键释放空间'
                : '将设为常驻本地视频，不受临时缓存自动清理影响'}
          </span>
          <div className="flex items-center gap-2 shrink-0">
            <Button
              variant="standard"
              size="sm"
              disabled={downloading || installingTools}
              onClick={onClose}
            >
              取消
            </Button>
            <Button
              variant="accent"
              size="sm"
              data-testid="video-download-confirm-btn"
              disabled={loading || downloading || installingTools || !selectedOption}
              onClick={() => void handlePrimaryAction()}
            >
              {selectedNeedsLogin || selectedNeedsVip ? (
                <Person16Regular className="w-3.5 h-3.5" />
              ) : (
                <ArrowDownload16Regular className="w-3.5 h-3.5" />
              )}
              <span>{primaryCtaLabel}</span>
            </Button>
          </div>
        </div>
      }
    >
      <div data-testid="video-download-modal" className="flex flex-col gap-3.5">
        {/* 1. Platform Login Guidance / Signed-in Account Card */}
        {probe?.platform && platformStyle && (
          <div
            data-testid="video-download-auth-card"
            className={
              probe.account?.signedIn
                ? 'rounded-[var(--win-radius-card)] bg-[var(--bg-subtle)]/70 border border-[var(--win-stroke-card)] px-3.5 py-2.5 flex flex-col gap-2'
                : 'rounded-[var(--win-radius-card)] bg-[var(--accent-soft)]/50 border border-[var(--accent)]/25 px-3.5 py-3 flex flex-col gap-2.5'
            }
          >
            {probe.account?.signedIn ? (
              <>
                <div className="flex items-center justify-between gap-2.5">
                  <div className="flex items-center gap-2.5 min-w-0">
                    {accountAvatarSrc ? (
                      <img
                        src={accountAvatarSrc}
                        alt={probe.account.displayName ?? platformStyle.label}
                        referrerPolicy="no-referrer"
                        className="w-7 h-7 rounded-full object-cover bg-[var(--bg-elevated)] shrink-0"
                      />
                    ) : (
                      <span
                        style={{ backgroundColor: platformStyle.bg }}
                        className="w-7 h-7 rounded-full text-white text-[11px] font-bold inline-flex items-center justify-center shrink-0"
                      >
                        {(probe.account.displayName || platformStyle.label).slice(0, 1).toUpperCase()}
                      </span>
                    )}
                    <div className="min-w-0">
                      <div className="flex items-center gap-1.5 min-w-0">
                        <CheckmarkCircle16Filled className="w-3.5 h-3.5 text-[var(--success)] shrink-0" />
                        <span className="text-[12.5px] font-semibold text-[var(--text-primary)] truncate">
                          {probe.account.displayName || `${platformStyle.label} 账号`}
                        </span>
                        {probe.account.isVip && (
                          <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--warning)]/18 text-[var(--warning)] text-[10px] font-semibold shrink-0">
                            {probe.account.vipLabel || '大会员'}
                          </span>
                        )}
                      </div>
                      {probe.loginGuidance && (
                        <p className="text-[11px] text-[var(--text-secondary)] mt-0.5 leading-snug">
                          {probe.loginGuidance}
                        </p>
                      )}
                    </div>
                  </div>
                  <div className="flex items-center gap-1.5 shrink-0">
                    <Button
                      variant="subtle"
                      size="xs"
                      disabled={checkingAuth || downloading || installingTools}
                      onClick={() => void handleCheckAuth()}
                    >
                      <ArrowSync16Regular
                        className={`w-3.5 h-3.5 ${checkingAuth ? 'animate-spin motion-reduce:animate-none' : ''}`}
                      />
                      刷新
                    </Button>
                    <Button
                      variant="subtle"
                      size="xs"
                      disabled={signingOut || downloading || installingTools}
                      data-testid="video-download-signout-btn"
                      onClick={() => void handleSignOut()}
                    >
                      退出
                    </Button>
                  </div>
                </div>
                {waitingForLogin && (
                  <div className="flex items-center justify-between gap-2 pt-2 border-t border-[var(--win-stroke-divider)]">
                    <span className="text-[11.5px] text-[var(--accent)] font-medium">
                      已打开账号切换窗口… 在官方窗口登录大会员账号后将自动刷新 4K / 高帧率选项
                    </span>
                    <Button
                      variant="standard"
                      size="xs"
                      data-testid="video-download-check-auth-btn"
                      disabled={checkingAuth || downloading || installingTools}
                      onClick={() => void handleCheckAuth()}
                    >
                      <ArrowSync16Regular
                        className={`w-3.5 h-3.5 ${checkingAuth ? 'animate-spin motion-reduce:animate-none' : ''}`}
                      />
                      刷新状态
                    </Button>
                  </div>
                )}
              </>
            ) : (
              <>
                <div className="flex items-start justify-between gap-3">
                  <div className="min-w-0 flex flex-col gap-1">
                    <div className="text-[13px] font-semibold text-[var(--text-primary)]">
                      登录 {platformStyle.label} 解锁高分辨率视频
                    </div>
                    <p className="text-[12px] leading-relaxed text-[var(--text-secondary)]">
                      {probe.loginGuidance ||
                        `登录 ${platformStyle.label} 账号后可获取 1080P 及以上高清视频流。`}
                    </p>
                  </div>
                  <Button
                    variant="accent"
                    size="xs"
                    data-testid="video-download-login-btn"
                    disabled={downloading || installingTools}
                    onClick={() => void handleOpenLogin(false)}
                    className="shrink-0"
                  >
                    <Person16Regular className="w-3.5 h-3.5" />
                    <span>{waitingForLogin ? '重新打开登录窗' : '前往登录'}</span>
                  </Button>
                </div>

                {waitingForLogin && (
                  <div className="flex items-center justify-between gap-2 pt-2 border-t border-[var(--accent)]/20">
                    <span className="text-[11.5px] text-[var(--accent)] font-medium">
                      等待登录完成… 在官方窗口登录成功后将自动关闭并刷新高清清晰度
                    </span>
                    <Button
                      variant="standard"
                      size="xs"
                      data-testid="video-download-check-auth-btn"
                      disabled={checkingAuth || downloading || installingTools}
                      onClick={() => void handleCheckAuth()}
                    >
                      <ArrowSync16Regular
                        className={`w-3.5 h-3.5 ${checkingAuth ? 'animate-spin motion-reduce:animate-none' : ''}`}
                      />
                      刷新状态
                    </Button>
                  </div>
                )}

                <div className="flex items-center gap-1.5 text-[11px] text-[var(--text-tertiary)]">
                  <ShieldCheckmark16Regular className="w-3.5 h-3.5 shrink-0" />
                  <span>仅通过 Windows 凭据管理器加密保存在本机，不会上传账号信息</span>
                </div>
              </>
            )}
          </div>
        )}

        {/* 2. High-Res Toolchain Readiness Card (shown when yt-dlp or FFmpeg missing) */}
        {probe && !probe.toolchain.readyForHighRes && (probe.engineGuidance || selectedNeedsTools) && (
          <div
            data-testid="video-download-toolchain-card"
            className="rounded-[var(--win-radius-card)] bg-[var(--bg-subtle)]/80 border border-[var(--win-stroke-card)] px-3.5 py-2.5 flex flex-col gap-2"
          >
            <div className="flex items-start justify-between gap-3">
              <div className="min-w-0 flex flex-col gap-0.5">
                <div className="flex items-center gap-1.5 text-[12.5px] font-semibold text-[var(--text-primary)]">
                  <Wrench16Regular className="w-3.5 h-3.5 text-[var(--accent)] shrink-0" />
                  <span>高清下载组件（yt-dlp + FFmpeg）</span>
                </div>
                <p className="text-[11.5px] leading-relaxed text-[var(--text-secondary)]">
                  {probe.engineGuidance ||
                    '安装开源 yt-dlp 与 FFmpeg 组件后，即可支持 1080P / 2K / 4K 高清音视频无损合并。'}
                </p>
              </div>
              <Button
                variant="standard"
                size="xs"
                data-testid="video-download-install-tools-btn"
                disabled={installingTools || downloading}
                onClick={() => void handleInstallTools()}
                className="shrink-0"
              >
                <ArrowDownload16Regular className="w-3.5 h-3.5" />
                <span>{installingTools ? '安装中…' : '一键安装组件'}</span>
              </Button>
            </div>

            {installProgress && (
              <div className="flex flex-col gap-1 pt-1">
                <div className="flex items-center justify-between text-[11px] text-[var(--text-secondary)]">
                  <span className="truncate">{installProgress.message}</span>
                  <span className="charkle-tabular shrink-0">
                    {Math.round(Math.max(0, Math.min(1, installProgress.fraction)) * 100)}%
                  </span>
                </div>
                <div className="h-1.5 w-full rounded-full bg-[var(--bg-elevated)] overflow-hidden">
                  <div
                    style={{
                      transform: `scaleX(${Math.max(0.05, Math.min(1, installProgress.fraction))})`,
                    }}
                    className="h-full w-full origin-left rounded-full bg-[var(--accent)] transition-transform duration-150 motion-reduce:transition-none"
                  />
                </div>
              </div>
            )}
          </div>
        )}

        {/* 3. Resolution List */}
        <div className="flex flex-col gap-2">
          <div className="flex items-center justify-between gap-2">
            <span className="text-[12px] font-semibold text-[var(--text-secondary)]">
              可用分辨率
            </span>
            <button
              type="button"
              disabled={loading || downloading || installingTools}
              onClick={() => void runProbe(true)}
              className="inline-flex items-center gap-1 text-[11.5px] text-[var(--text-secondary)] hover:text-[var(--text-primary)] disabled:opacity-50 cursor-pointer"
            >
              <ArrowSync16Regular
                className={`w-3.5 h-3.5 ${loading ? 'animate-spin motion-reduce:animate-none' : ''}`}
              />
              <span>重新探测</span>
            </button>
          </div>

          {loading && !probe ? (
            <div
              data-testid="video-download-probing"
              className="py-8 flex flex-col items-center justify-center gap-2 text-[12px] text-[var(--text-secondary)] rounded-[var(--win-radius-card)] bg-[var(--bg-subtle)]/50 border border-[var(--win-stroke-card)]"
            >
              <ArrowSync16Regular className="w-4 h-4 text-[var(--accent)] animate-spin motion-reduce:animate-none" />
              <span>正在探测该视频可用的清晰度与编码规格…</span>
            </div>
          ) : probeError ? (
            <div className="p-3 rounded-[var(--win-radius-card)] bg-[var(--danger)]/10 border border-[var(--danger)]/25 text-[12px] text-[var(--danger)] flex items-center justify-between gap-2">
              <span className="inline-flex items-center gap-1.5">
                <Warning16Regular className="w-4 h-4 shrink-0" />
                <span>{probeError}</span>
              </span>
              <Button variant="standard" size="xs" onClick={() => void runProbe(false)}>
                重试
              </Button>
            </div>
          ) : probe && probe.options.length > 0 ? (
            <div role="radiogroup" aria-label="选择视频清晰度" className="flex flex-col gap-1.5">
              {probe.options.map((opt) => {
                const isSelected = selectedOption?.id === opt.id;
                const locked = opt.requiresLogin || opt.requiresVip;
                const missingTools = optionNeedsToolchain(opt, probe);
                const metaParts: string[] = [];
                if (opt.width && opt.height) {
                  metaParts.push(`${opt.width}×${opt.height}`);
                } else if (opt.height) {
                  metaParts.push(`${opt.height}p`);
                }
                if (opt.fps && opt.fps >= 48) {
                  metaParts.push(`${opt.fps}fps`);
                }
                if (opt.codec) {
                  metaParts.push(opt.codec);
                }
                if (opt.fileSizeBytes && opt.fileSizeBytes > 0) {
                  metaParts.push(`约 ${formatBytes(opt.fileSizeBytes)}`);
                }

                return (
                  <button
                    key={opt.id}
                    type="button"
                    role="radio"
                    aria-checked={isSelected}
                    data-testid={`video-quality-option-${opt.id}`}
                    disabled={downloading || installingTools}
                    onClick={() => {
                      setSelectedId(opt.id);
                      setActionError(null);
                    }}
                    className={[
                      'w-full px-3 py-2.5 rounded-[var(--win-radius-control)] border text-left flex items-center justify-between gap-3 cursor-pointer disabled:opacity-60',
                      isSelected
                        ? 'bg-[var(--accent-soft)]/70 border-[var(--accent)] text-[var(--text-primary)]'
                        : 'bg-[var(--bg-subtle)]/55 hover:bg-[var(--win-subtle-hover)] border-[var(--win-stroke-card)] text-[var(--text-primary)]',
                    ].join(' ')}
                  >
                    <div className="flex items-center gap-2.5 min-w-0">
                      <span
                        className={[
                          'w-4 h-4 rounded-full border flex items-center justify-center shrink-0',
                          isSelected
                            ? 'border-[var(--accent)] bg-[var(--accent)]'
                            : 'border-[var(--border-strong)] bg-[var(--bg-elevated)]',
                        ].join(' ')}
                      >
                        {isSelected && <span className="w-1.5 h-1.5 rounded-full bg-white" />}
                      </span>
                      <div className="min-w-0">
                        <div className="flex items-center gap-1.5 min-w-0">
                          <span className="text-[13px] font-semibold truncate">{opt.label}</span>
                          {opt.id === probe.recommendedOptionId && !locked && (
                            <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent)]/14 text-[var(--accent)] text-[10px] font-semibold shrink-0">
                              推荐
                            </span>
                          )}
                        </div>
                        {metaParts.length > 0 && (
                          <div className="text-[11px] text-[var(--text-secondary)] charkle-tabular truncate mt-0.5">
                            {metaParts.join(' · ')}
                          </div>
                        )}
                      </div>
                    </div>

                    <div className="flex items-center gap-1.5 shrink-0">
                      {opt.requiresLogin ? (
                        <span className="inline-flex items-center gap-1 px-2 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--warning)]/16 text-[var(--warning)] text-[10.5px] font-semibold">
                          <LockClosed16Regular className="w-3 h-3" />
                          需登录
                        </span>
                      ) : opt.requiresVip ? (
                        <span className="inline-flex items-center gap-1 px-2 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--warning)]/16 text-[var(--warning)] text-[10.5px] font-semibold">
                          <LockClosed16Regular className="w-3 h-3" />
                          需大会员
                        </span>
                      ) : missingTools ? (
                        <span className="inline-flex items-center gap-1 px-2 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] text-[var(--text-secondary)] text-[10.5px] font-medium">
                          需高清组件
                        </span>
                      ) : opt.badge ? (
                        <span className="px-2 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] text-[var(--text-secondary)] text-[10.5px] font-semibold">
                          {opt.badge}
                        </span>
                      ) : null}
                    </div>
                  </button>
                );
              })}
            </div>
          ) : null}
        </div>

        {/* 3.5 Storage Policy (Temporary Cache by default vs. Pinned Offline) */}
        <div
          data-testid="video-download-storage-policy"
          className="rounded-[var(--win-radius-card)] bg-[var(--bg-subtle)]/55 border border-[var(--win-stroke-card)] px-3 py-2.5 flex items-center justify-between gap-3 flex-wrap"
        >
          <div className="min-w-0 flex flex-col gap-0.5">
            <span className="text-[12px] font-semibold text-[var(--text-primary)]">
              本地存储方式
            </span>
            <span className="text-[11px] text-[var(--text-secondary)]">
              {storagePolicy === 'temporaryCache'
                ? '仅作本地临时缓存，随时可手动释放视频空间并保留书签与片段标注'
                : '下载后同时设为「始终保留在本地」，跳过一键清理与缓存上限回收'}
            </span>
          </div>
          <SegmentedControl<VideoDownloadStoragePolicy>
            value={storagePolicy}
            onChange={setStoragePolicy}
            disabled={downloading || installingTools}
            ariaLabel="下载视频本地存储方式"
            options={[
              { value: 'temporaryCache', label: '临时缓存（推荐）' },
              { value: 'pinnedOffline', label: '常驻本地' },
            ]}
          />
        </div>

        {/* 4. Action Error Banner */}
        {actionError && (
          <div
            data-testid="video-download-error-banner"
            className="px-3 py-2 rounded-[var(--win-radius-control)] bg-[var(--danger)]/10 border border-[var(--danger)]/25 text-[12px] text-[var(--danger)] flex items-start gap-2"
          >
            <Warning16Regular className="w-4 h-4 shrink-0 mt-0.5" />
            <span>{actionError}</span>
          </div>
        )}
      </div>
    </ModalShell>
  );
};
