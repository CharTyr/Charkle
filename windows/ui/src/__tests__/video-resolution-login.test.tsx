import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { InspectorView } from '../features/inspector/InspectorView';
import { SocialPostViewer } from '../features/quicklook/SocialPostViewer';
import { VideoDownloadSettingsSection } from '../features/video/VideoDownloadSettingsSection';
import { useCoordinatorStore, useLibraryStore } from '../stores';
import {
  loadPreferredVideoResolution,
  savePreferredVideoResolution,
  type AssetRecord,
} from '../types/domain';

function makeVideoBookmark(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? 'BILI-HD-01',
    contentHash: 'hash-bili-hd',
    folderID: null,
    mediaKind: 'webBookmark',
    mimeType: 'text/uri-list',
    title: '电影级自然光布光实战（4K）',
    fileName: 'bili-lighting.url',
    notes: '',
    tags: ['布光'],
    suggestedTags: [],
    rating: 0,
    pixelWidth: 1280,
    pixelHeight: 720,
    fileSizeBytes: 512,
    dominantColors: [{ hex: '#2A60E0', l: 42, a: 28, b: -58, proportion: 0.7 }],
    waveformPeaks: [],
    pinnedOffline: false,
    isLocalOriginalCached: true,
    isTrashed: false,
    durationSeconds: 320,
    sourceURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    sourceDomain: 'www.bilibili.com',
    createdAt: 1000,
    updatedAt: 1000,
    updatedHLC: 1,
    richMetadata: {
      socialPost: {
        platform: 'bilibili',
        authorName: '影视布光实验室',
        authorHandle: 'UP 99012',
        articleTitle: '电影级自然光布光实战（4K）',
        bodyText: '完整讲解 4K 高清布光方案。',
        mediaURLs: ['https://i0.hdslb.com/bfs/archive/cover.jpg'],
        mediaThumbnailURLs: ['https://i0.hdslb.com/bfs/archive/cover.jpg'],
        attachments: [
          {
            id: 'bili-0',
            kind: 'video',
            url: 'https://www.bilibili.com/video/BV1GJ411x7h7',
            thumbnailURL: 'https://i0.hdslb.com/bfs/archive/cover.jpg',
          },
        ],
        hasVideo: true,
        originalURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
        videoDurationSeconds: 320,
        videoID: 'BV1GJ411x7h7',
        videoCID: 778899,
      },
    },
    ...overrides,
  };
}

describe('Windows high-resolution video download, resolution picker & platform login guidance', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    mock = new InMemoryMockTransport(false);
    setTransport(mock);
    savePreferredVideoResolution('highest');
    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      folders: [],
      smartFolders: [],
      tagCounts: [],
      thumbnailRevisions: {},
      bootstrapped: true,
    });
    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      selectedAssetIds: [],
      quickLookAssetId: null,
      toasts: [],
    });
  });

  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
  });

  it('guides guest Bilibili user to sign in, auto-unlocks 4K/1080P on login, and passes chosen resolution', async () => {
    const biliAsset = makeVideoBookmark();
    mock.seedAssets([biliAsset]);
    useLibraryStore.setState({ assets: [biliAsset], allAssets: [biliAsset] });

    render(<SocialPostViewer asset={biliAsset} />);

    // 1. Open resolution picker modal
    fireEvent.click(screen.getByTestId('video-bookmark-save-asset'));
    expect(await screen.findByTestId('video-download-modal')).toBeInTheDocument();

    // 2. Guest state shows Bilibili login guidance and locked 1080P / 4K options
    expect(screen.getByText('登录 Bilibili 解锁高分辨率视频')).toBeInTheDocument();
    const opt1080 = await screen.findByTestId('video-quality-option-bili:qn:80');
    const opt4k = screen.getByTestId('video-quality-option-bili:qn:120');
    expect(opt1080.textContent).toContain('需登录');
    expect(opt4k.textContent).toContain('需登录');

    // Selecting locked 1080P turns the primary CTA into a guided login action
    fireEvent.click(opt1080);
    expect(screen.getByTestId('video-download-confirm-btn').textContent).toContain(
      '登录 Bilibili 并解锁',
    );

    // 3. Trigger native WebView2 login window
    fireEvent.click(screen.getByTestId('video-download-login-btn'));
    await waitFor(() => {
      expect(mock.mockOpenedVideoLoginPlatforms).toEqual(['bilibili']);
    });

    // 4. Simulate completing VIP login inside WebView2 -> modal auto-reprobes and unlocks 4K & 1080P
    mock.emitMockVideoAuthChanged('bilibili', {
      displayName: '设计阿明',
      isVip: true,
      vipLabel: '年度大会员',
    });

    expect(await screen.findByText('设计阿明')).toBeInTheDocument();
    expect(screen.getByText('年度大会员')).toBeInTheDocument();

    // 5. Select 4K 超清 and confirm download -> forwards bilibiliQn=120 & maxHeight=2160
    const unlocked4k = await screen.findByTestId('video-quality-option-bili:qn:120');
    expect(unlocked4k.textContent).not.toContain('需登录');
    expect(unlocked4k.textContent).not.toContain('需大会员');
    fireEvent.click(unlocked4k);
    expect(screen.getByTestId('video-download-confirm-btn').textContent).toContain('4K 超清');

    fireEvent.click(screen.getByTestId('video-download-confirm-btn'));
    await waitFor(() => {
      expect(mock.mockExtractedAttachments).toHaveLength(1);
    });
    expect(mock.mockExtractedAttachments[0].videoPreference).toMatchObject({
      qualityId: 'bili:qn:120',
      maxHeight: 2160,
      bilibiliQn: 120,
    });

    // Re-rendering merged bookmark exposes "切换清晰度 / 重新下载" inside the unified "本地缓存 ▾" status menu
    cleanup();
    const merged = useLibraryStore.getState().assets[0];
    render(<SocialPostViewer asset={merged} />);
    fireEvent.click(screen.getByTestId('video-bookmark-local-badge'));
    expect(await screen.findByTestId('video-bookmark-redownload-quality')).toBeInTheDocument();
  });

  it('offers one-click yt-dlp + FFmpeg install when high-res toolchain is missing for YouTube 1080P/4K', async () => {
    mock.mockVideoToolchain = {
      ...mock.mockVideoToolchain,
      ytDlpInstalled: false,
      ytDlpPath: null,
      ytDlpVersion: null,
      ffmpegInstalled: false,
      ffmpegPath: null,
      ffmpegVersion: null,
      readyForHighRes: false,
    };

    const ytAsset = makeVideoBookmark({
      id: 'YT-HD-01',
      title: 'Cinematic Color Grading 4K',
      sourceURL: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      sourceDomain: 'www.youtube.com',
      richMetadata: {
        socialPost: {
          platform: 'youtube',
          authorName: 'Color Lab',
          authorHandle: '@colorlab',
          articleTitle: 'Cinematic Color Grading 4K',
          bodyText: '4K grading breakdown.',
          mediaURLs: ['https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg'],
          mediaThumbnailURLs: ['https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg'],
          attachments: [
            {
              id: 'yt-0',
              kind: 'video',
              url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
              thumbnailURL: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg',
            },
          ],
          hasVideo: true,
          originalURL: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
          videoID: 'dQw4w9WgXcQ',
        },
      },
    });
    mock.seedAssets([ytAsset]);
    useLibraryStore.setState({ assets: [ytAsset], allAssets: [ytAsset] });
    useCoordinatorStore.setState({ selectedAssetIds: [ytAsset.id] });

    render(<InspectorView />);
    fireEvent.click(screen.getByTestId('inspector-group-toggle-sourceMedia'));
    fireEvent.click(screen.getByRole('button', { name: '下载视频到本地' }));
    expect(await screen.findByTestId('video-download-modal')).toBeInTheDocument();
    expect(await screen.findByTestId('video-download-toolchain-card')).toBeInTheDocument();

    // Clicking 4K shows "安装组件并下载" when yt-dlp/FFmpeg are missing
    fireEvent.click(screen.getByTestId('video-quality-option-ytdlp:height:2160'));
    expect(screen.getByTestId('video-download-confirm-btn').textContent).toContain('安装组件并下载');

    // One-click install brings toolchain ready and hides missing-engine banner
    fireEvent.click(screen.getByTestId('video-download-install-tools-btn'));
    await waitFor(() => {
      expect(mock.mockVideoToolchain.readyForHighRes).toBe(true);
    });
    await waitFor(() => {
      expect(screen.queryByTestId('video-download-toolchain-card')).not.toBeInTheDocument();
    });
    expect(screen.getByTestId('video-download-confirm-btn').textContent).toContain('开始下载');
  });

  it('manages preferred resolution, toolchain status, and platform accounts in Settings', async () => {
    mock.mockVideoToolchain = {
      ...mock.mockVideoToolchain,
      ytDlpInstalled: false,
      ffmpegInstalled: false,
      readyForHighRes: false,
    };

    render(<VideoDownloadSettingsSection />);
    expect(screen.getByTestId('settings-video-download-section')).toBeInTheDocument();

    // Change default preferred resolution preset
    fireEvent.click(screen.getByRole('radio', { name: '1080P' }));
    expect(loadPreferredVideoResolution()).toBe('1080');

    // One-click install toolchain from Settings
    fireEvent.click(screen.getByTestId('settings-install-video-tools-btn'));
    await waitFor(() => {
      expect(mock.mockVideoToolchain.readyForHighRes).toBe(true);
    });

    // Sign in to Bilibili and then sign out
    fireEvent.click(screen.getByTestId('settings-video-login-bilibili'));
    await waitFor(() => {
      expect(mock.mockOpenedVideoLoginPlatforms).toContain('bilibili');
    });
    mock.emitMockVideoAuthChanged('bilibili', { displayName: '设置页测试用户' });
    expect(await screen.findByTestId('settings-video-signout-bilibili')).toBeInTheDocument();

    fireEvent.click(screen.getByTestId('settings-video-signout-bilibili'));
    await waitFor(() => {
      expect(mock.mockVideoAccounts.bilibili.signedIn).toBe(false);
    });
  });

  it('passes clearExisting=true and shows waiting status when switching to a VIP account from a regular signed-in Bilibili account', async () => {
    mock.mockVideoAccounts.bilibili = {
      platform: 'bilibili',
      signedIn: true,
      displayName: '普通B站用户',
      handle: 'UID 10001',
      avatarUrl: null,
      isVip: false,
      vipLabel: null,
      cookieCount: 4,
      updatedAt: '2026-11-28T00:00:00Z',
    };

    const biliAsset = makeVideoBookmark({ id: 'BILI-VIP-SWITCH' });
    mock.seedAssets([biliAsset]);
    useLibraryStore.setState({ assets: [biliAsset], allAssets: [biliAsset] });

    render(<SocialPostViewer asset={biliAsset} />);
    fireEvent.click(screen.getByTestId('video-bookmark-save-asset'));
    expect(await screen.findByText('普通B站用户')).toBeInTheDocument();

    // Select VIP-only 4K option -> CTA becomes "切换大会员账号"
    fireEvent.click(await screen.findByTestId('video-quality-option-bili:qn:120'));
    const cta = screen.getByTestId('video-download-confirm-btn');
    expect(cta.textContent).toContain('切换大会员账号');

    // Clicking "切换大会员账号" must clear existing session (clearExisting=true) and display waiting bar
    fireEvent.click(cta);
    await waitFor(() => {
      expect(mock.mockOpenedVideoLoginCalls).toEqual([
        { platform: 'bilibili', clearExisting: true },
      ]);
    });
    expect(screen.getByTestId('video-download-check-auth-btn')).toBeInTheDocument();
  });
});
