import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  ArrowDownload16Regular,
  ArrowSync16Regular,
  Cloud16Regular,
  Person16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import { SegmentedControl } from '../../design-system';
import { useCoordinatorStore, useLibraryStore, useSyncAIStore } from '../../stores';
import {
  loadPreferredVideoResolution,
  savePreferredVideoResolution,
  type VideoAuthPlatform,
  type VideoDownloadStoragePolicy,
  type VideoDownloadToolchainStatus,
  type VideoPlatformAccountStatus,
  type VideoPreferredResolutionPreset,
  type VideoToolInstallProgress,
} from '../../types/domain';
import {
  formatBytes,
  SettingsButton,
  SettingsCardDivider,
  SettingsRow,
  SettingsSection,
  SettingsStatusBadge,
} from '../settings/SettingsChrome';

const PLATFORM_META: Array<{
  platform: VideoAuthPlatform;
  title: string;
  hint: string;
}> = [
  {
    platform: 'bilibili',
    title: 'Bilibili 账号',
    hint: '登录后解锁 1080P 高清，大会员支持 1080P60 与 4K 超清',
  },
  {
    platform: 'youtube',
    title: 'YouTube / Google 账号',
    hint: '登录后可稳定解析 1080P / 2K / 4K 高清流，减少限流与年龄限制拦截',
  },
  {
    platform: 'douyin',
    title: '抖音账号',
    hint: '登录后可获取更稳定的高清源流，减少过期直链导致的下载失败',
  },
];

/**
 * Settings section inside «插件与扩展» managing:
 * - Default preferred video resolution preset (`最高可用` / `4K` / `2K` / `1080P` / `720P`)
 * - Managed open-source high-res video tools (`yt-dlp` + `FFmpeg`) with SHA-256 verified install
 * - Native WebView2 platform login sessions stored in Windows Credential Manager (DPAPI)
 */
function upsertVideoAccountStatus(
  prev: VideoPlatformAccountStatus[],
  next: VideoPlatformAccountStatus,
): VideoPlatformAccountStatus[] {
  const exists = prev.some((a) => a.platform === next.platform);
  if (!exists) return [...prev, next];
  return prev.map((a) => (a.platform === next.platform ? next : a));
}

export const VideoDownloadSettingsSection: React.FC = () => {
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const setSettingsTab = useCoordinatorStore((s) => s.setSettingsTab);
  const videoDownloadStoragePolicy = useCoordinatorStore((s) => s.videoDownloadStoragePolicy);
  const setVideoDownloadStoragePolicy = useCoordinatorStore((s) => s.setVideoDownloadStoragePolicy);
  const cacheStats = useSyncAIStore((s) => s.cacheStats);
  const syncing = useSyncAIStore((s) => s.syncing);
  const migrating = useSyncAIStore((s) => s.migrating);
  const refreshDownloadedVideoCache = useSyncAIStore((s) => s.refreshDownloadedVideoCache);
  const releaseAllDownloadedVideoCache = useLibraryStore((s) => s.releaseAllDownloadedVideoCache);

  const [preferredRes, setPreferredRes] = useState<VideoPreferredResolutionPreset>(() =>
    loadPreferredVideoResolution(),
  );
  const [toolchain, setToolchain] = useState<VideoDownloadToolchainStatus | null>(null);
  const [accounts, setAccounts] = useState<VideoPlatformAccountStatus[]>([]);
  const [installingTools, setInstallingTools] = useState(false);
  const [installProgress, setInstallProgress] = useState<VideoToolInstallProgress | null>(null);
  const [busyPlatform, setBusyPlatform] = useState<VideoAuthPlatform | null>(null);
  const [waitingLoginPlatform, setWaitingLoginPlatform] = useState<VideoAuthPlatform | null>(null);
  const [releasingVideos, setReleasingVideos] = useState(false);

  const mountedRef = useRef(true);
  const refreshSeqRef = useRef(0);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const refreshState = useCallback(async () => {
    const seq = ++refreshSeqRef.current;
    try {
      const [tc, accs] = await Promise.all([
        getTransport().getVideoDownloadToolchainStatus(),
        getTransport().videoAuthListAccounts(),
      ]);
      if (!mountedRef.current || seq !== refreshSeqRef.current) return;
      setToolchain(tc);
      setAccounts(accs);
      void refreshDownloadedVideoCache();
    } catch {
      // Non-fatal in preview mode
    }
  }, [refreshDownloadedVideoCache]);

  useEffect(() => {
    void refreshState();
  }, [refreshState]);

  useEffect(() => {
    let active = true;
    let unsub: (() => void) | null = null;
    void getTransport()
      .subscribeEvents({
        onVideoAuthChanged: (evt) => {
          if (!active) return;
          setAccounts((prev) => upsertVideoAccountStatus(prev, evt.status));
          setWaitingLoginPlatform((cur) => (cur === evt.platform ? null : cur));
          setBusyPlatform((cur) => (cur === evt.platform ? null : cur));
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
  }, []);

  const handleInstallTools = async (forceReinstall: boolean) => {
    if (installingTools) return;
    setInstallingTools(true);
    setInstallProgress({
      tool: 'yt-dlp',
      phase: 'checking',
      message: '正在查询 yt-dlp 与 FFmpeg 最新版本…',
      downloadedBytes: 0,
      totalBytes: 0,
      fraction: 0.05,
    });
    try {
      const res = await getTransport().installVideoDownloadTools(forceReinstall);
      if (mountedRef.current) {
        setToolchain(res.toolchain);
      }
      pushToast({
        message: '高清视频下载组件（yt-dlp + FFmpeg）已安装就绪',
        tone: 'success',
      });
    } catch (err) {
      pushToast({
        message: err instanceof Error ? err.message : '安装高清下载组件失败',
        tone: 'error',
      });
    } finally {
      if (mountedRef.current) {
        setInstallingTools(false);
        setInstallProgress(null);
      }
    }
  };

  const handleLogin = async (platform: VideoAuthPlatform) => {
    if (busyPlatform !== null) return;
    setBusyPlatform(platform);
    try {
      await getTransport().videoAuthOpenLogin(platform);
      if (mountedRef.current) {
        setWaitingLoginPlatform(platform);
      }
    } catch (err) {
      pushToast({
        message: err instanceof Error ? err.message : '无法打开平台登录窗口',
        tone: 'error',
      });
    } finally {
      if (mountedRef.current) {
        setBusyPlatform((cur) => (cur === platform ? null : cur));
      }
    }
  };

  const handleRefreshAccount = async (platform: VideoAuthPlatform) => {
    if (busyPlatform !== null) return;
    setBusyPlatform(platform);
    try {
      const status = await getTransport().videoAuthCheckSession(platform);
      if (mountedRef.current) {
        setAccounts((prev) => upsertVideoAccountStatus(prev, status));
        if (status.signedIn) {
          setWaitingLoginPlatform((cur) => (cur === platform ? null : cur));
        }
      }
      pushToast({
        message: status.signedIn
          ? `已确认登录：${status.displayName ?? platform}`
          : '当前尚未检测到有效登录态',
        tone: status.signedIn ? 'success' : 'info',
      });
    } catch (err) {
      pushToast({
        message: err instanceof Error ? err.message : '刷新登录态失败',
        tone: 'error',
      });
    } finally {
      if (mountedRef.current) {
        setBusyPlatform((cur) => (cur === platform ? null : cur));
      }
    }
  };

  const handleSignOut = async (platform: VideoAuthPlatform) => {
    if (busyPlatform !== null) return;
    setBusyPlatform(platform);
    try {
      const status = await getTransport().videoAuthSignOut(platform);
      if (mountedRef.current) {
        setAccounts((prev) => upsertVideoAccountStatus(prev, status));
        setWaitingLoginPlatform((cur) => (cur === platform ? null : cur));
      }
      pushToast({ message: '已清除本机保存的平台登录态', tone: 'info' });
    } catch (err) {
      pushToast({
        message: err instanceof Error ? err.message : '退出登录失败',
        tone: 'error',
      });
    } finally {
      if (mountedRef.current) {
        setBusyPlatform((cur) => (cur === platform ? null : cur));
      }
    }
  };

  const accountByPlatform = (platform: VideoAuthPlatform): VideoPlatformAccountStatus | undefined =>
    accounts.find((a) => a.platform === platform);

  const toolsReady = Boolean(toolchain?.readyForHighRes);

  return (
    <div data-testid="settings-video-download-section">
      <SettingsSection title="高清视频下载与平台账号">
        <SettingsRow
          title="默认推荐清晰度"
          subtitle="打开下载清晰度弹窗时将自动优先选中此规格（仍可随时手动切换）"
        >
          <SegmentedControl<VideoPreferredResolutionPreset>
            value={preferredRes}
            onChange={(next) => {
              setPreferredRes(next);
              savePreferredVideoResolution(next);
            }}
            ariaLabel="默认推荐视频清晰度"
            options={[
              { value: 'highest', label: '最高可用' },
              { value: '2160', label: '4K' },
              { value: '1440', label: '2K' },
              { value: '1080', label: '1080P' },
              { value: '720', label: '720P' },
            ]}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="默认下载存储方式"
          subtitle="默认按需下载为本地临时缓存，随时可一键释放视频空间并保留原书签、封面与片段标注"
        >
          <SegmentedControl<VideoDownloadStoragePolicy>
            value={videoDownloadStoragePolicy}
            onChange={setVideoDownloadStoragePolicy}
            ariaLabel="默认视频下载存储方式"
            options={[
              { value: 'temporaryCache', label: '临时缓存（推荐）' },
              { value: 'pinnedOffline', label: '常驻本地' },
            ]}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="已下载视频本地缓存"
          subtitle={
            (cacheStats?.downloadedVideoCount ?? 0) > 0
              ? `当前已下载 ${cacheStats?.downloadedVideoCount ?? 0} 个视频（共 ${formatBytes(cacheStats?.downloadedVideoBytes ?? 0)}，其中可释放临时缓存 ${cacheStats?.reclaimableVideoCount ?? 0} 个 / ${formatBytes(cacheStats?.reclaimableVideoBytes ?? 0)}）`
              : '当前未占用本地视频缓存，所有视频书签均以零占用在线流式播放'
          }
        >
          <SettingsButton
            variant="standard"
            size="xs"
            onClick={() => setSettingsTab('library')}
          >
            查看明细
          </SettingsButton>
          <SettingsButton
            variant="standard"
            size="xs"
            loading={releasingVideos}
            disabled={(cacheStats?.reclaimableVideoCount ?? 0) === 0 || syncing || migrating}
            data-testid="video-settings-release-cache-btn"
            onClick={async () => {
              setReleasingVideos(true);
              try {
                await releaseAllDownloadedVideoCache(false);
              } finally {
                setReleasingVideos(false);
              }
            }}
          >
            <Cloud16Regular className="w-3.5 h-3.5 shrink-0" />
            {releasingVideos ? '释放中…' : '释放临时视频'}
          </SettingsButton>
        </SettingsRow>

        <SettingsCardDivider />

        <div>
          <SettingsRow
            title="高清下载组件（yt-dlp + FFmpeg）"
            subtitle={
              toolsReady
                ? `已就绪 · yt-dlp ${toolchain?.ytDlpVersion ?? '已安装'} · FFmpeg ${toolchain?.ffmpegVersion ?? '已安装'}`
                : '从官方 GitHub Releases 下载并校验完整性，用于 1080P / 2K / 4K 高清流解析与无损封装'
            }
            subtitleTone={toolsReady ? 'positive' : 'default'}
          >
            <SettingsStatusBadge
              text={toolsReady ? '组件可用' : '待安装'}
              tone={toolsReady ? 'positive' : 'neutral'}
            />
            <SettingsButton
              variant={toolsReady ? 'standard' : 'accent'}
              loading={installingTools}
              data-testid="settings-install-video-tools-btn"
              onClick={() => void handleInstallTools(toolsReady)}
            >
              <ArrowDownload16Regular className="w-3.5 h-3.5 shrink-0" />
              {installingTools ? '安装中…' : toolsReady ? '更新组件' : '一键安装组件'}
            </SettingsButton>
          </SettingsRow>

          {installProgress && (
            <div className="px-4 pb-3 flex flex-col gap-1">
              <div className="flex items-center justify-between text-[11px] text-[var(--text-secondary)]">
                <span className="truncate">{installProgress.message}</span>
                <span className="charkle-tabular shrink-0">
                  {Math.round(Math.max(0, Math.min(1, installProgress.fraction)) * 100)}%
                </span>
              </div>
              <div className="h-1.5 w-full rounded-full bg-[var(--settings-subtle)] overflow-hidden">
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

        {PLATFORM_META.map((item) => {
          const acc = accountByPlatform(item.platform);
          const signedIn = Boolean(acc?.signedIn);
          const busy = busyPlatform === item.platform;
          const anyBusy = busyPlatform !== null;
          const waiting = waitingLoginPlatform === item.platform && !signedIn;
          return (
            <React.Fragment key={item.platform}>
              <SettingsCardDivider />
              <SettingsRow
                title={item.title}
                subtitle={
                  signedIn
                    ? `已登录：${acc?.displayName ?? item.title}${acc?.isVip ? ` · ${acc.vipLabel || '大会员'}` : ''}（本机 Windows 凭据加密保存）`
                    : item.hint
                }
                subtitleTone={signedIn ? 'positive' : 'default'}
              >
                <SettingsStatusBadge
                  text={signedIn ? (acc?.isVip ? acc.vipLabel || '大会员' : '已登录') : '未登录'}
                  tone={signedIn ? 'positive' : 'neutral'}
                />
                {signedIn ? (
                  <>
                    <SettingsButton
                      variant="standard"
                      size="xs"
                      disabled={anyBusy}
                      onClick={() => void handleRefreshAccount(item.platform)}
                    >
                      <ArrowSync16Regular
                        className={`w-3.5 h-3.5 shrink-0 ${busy ? 'animate-spin motion-reduce:animate-none' : ''}`}
                      />
                      刷新
                    </SettingsButton>
                    <SettingsButton
                      variant="standard"
                      size="xs"
                      disabled={anyBusy}
                      data-testid={`settings-video-signout-${item.platform}`}
                      onClick={() => void handleSignOut(item.platform)}
                    >
                      退出登录
                    </SettingsButton>
                  </>
                ) : (
                  <>
                    {waiting && (
                      <SettingsButton
                        variant="standard"
                        size="xs"
                        disabled={anyBusy}
                        onClick={() => void handleRefreshAccount(item.platform)}
                      >
                        <ArrowSync16Regular
                          className={`w-3.5 h-3.5 shrink-0 ${busy ? 'animate-spin motion-reduce:animate-none' : ''}`}
                        />
                        刷新状态
                      </SettingsButton>
                    )}
                    <SettingsButton
                      variant="standard"
                      size="xs"
                      disabled={anyBusy}
                      data-testid={`settings-video-login-${item.platform}`}
                      onClick={() => void handleLogin(item.platform)}
                    >
                      <Person16Regular className="w-3.5 h-3.5 shrink-0" />
                      {waiting ? '重新打开登录窗' : '前往登录'}
                    </SettingsButton>
                  </>
                )}
              </SettingsRow>
            </React.Fragment>
          );
        })}
      </SettingsSection>
    </div>
  );
};
