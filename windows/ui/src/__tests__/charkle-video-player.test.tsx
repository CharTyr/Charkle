import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import {
  buildDashMpdXml,
  pickPreferredTrackIndex,
} from '../features/quicklook/dashMpdBuilder';
import { QuickLookOverlay } from '../features/quicklook/QuickLookOverlay';
import { QuickLookStreamingVideoView } from '../features/quicklook/QuickLookStreamingVideoView';
import { SocialPostViewer } from '../features/quicklook/SocialPostViewer';
import { useCoordinatorStore, useLibraryStore } from '../stores';
import {
  loadPreferredStreamQuality,
  type AssetRecord,
  type VideoDashManifest,
} from '../types/domain';

function makeVideoBookmark(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? 'PLAYER-BILI-01',
    contentHash: 'hash-player-01',
    folderID: null,
    mediaKind: 'webBookmark',
    mimeType: 'text/markdown',
    title: '电影感调色工作流',
    fileName: 'color-workflow.md',
    notes: '',
    tags: [],
    suggestedTags: [],
    rating: 0,
    pixelWidth: 1920,
    pixelHeight: 1080,
    fileSizeBytes: 512,
    durationSeconds: 185,
    dominantColors: [{ hex: '#2A60E0', l: 48, a: 12, b: -54, proportion: 0.7 }],
    waveformPeaks: [],
    sourceURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    sourceDomain: 'www.bilibili.com',
    pinnedOffline: false,
    isLocalOriginalCached: true,
    isTrashed: false,
    createdAt: 1000,
    updatedAt: 1000,
    updatedHLC: 1,
    richMetadata: {
      socialPost: {
        platform: 'bilibili',
        authorName: '调色研究所',
        authorHandle: 'UP 888',
        bodyText: '实战演示。',
        articleTitle: '电影感调色工作流',
        mediaURLs: ['https://i0.hdslb.com/bfs/archive/cover.jpg'],
        mediaThumbnailURLs: ['https://i0.hdslb.com/bfs/archive/cover.jpg'],
        attachments: [
          {
            id: 'att-0',
            kind: 'video',
            url: 'https://www.bilibili.com/video/BV1GJ411x7h7',
            thumbnailURL: 'https://i0.hdslb.com/bfs/archive/cover.jpg',
          },
        ],
        hasVideo: true,
        originalURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
        videoDurationSeconds: 185,
        videoID: 'BV1GJ411x7h7',
        videoCID: 998877,
      },
    },
    ...overrides,
  };
}

describe('Charkle unified Fluent 2 video player & adaptive DASH/HLS resolution selection', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    window.localStorage.clear();
    mock = new InMemoryMockTransport(false);
    setTransport(mock);
    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      folders: [],
      smartFolders: [],
      tagCounts: [],
      thumbnailRevisions: {},
      videoRevisions: {},
      bootstrapped: true,
    });
    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      quickLookAssetId: null,
      toasts: [],
    });
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('builds standards-compliant DASH MPD XML, filters unsupported HEVC in favor of AV1/H.264, preserves backup BaseURLs, and bails out cleanly on unsupported audio', () => {
    const manifest: VideoDashManifest = {
      durationMs: 185_000,
      minBufferTimeMs: 1500,
      httpHeaders: {
        Referer: 'https://www.bilibili.com/video/BV1GJ411x7h7',
        'User-Agent': 'Mozilla/5.0',
      },
      videoTracks: [
        {
          id: 'bili-v-120-hevc',
          label: '4K 超清',
          height: 2160,
          width: 3840,
          fps: 30,
          bandwidth: 8_000_000,
          mimeType: 'video/mp4',
          codecs: 'hev1.1.6.L150.90',
          codecLabel: 'HEVC',
          baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/4k-hevc.m4s?sig=1&k=2',
          backupUrls: ['https://upos-hz-mirrorakam.akamaized.net/4k-hevc-bak.m4s?sig=1&k=2'],
          initRange: '0-991',
          indexRange: '992-2100',
          bilibiliQn: 120,
        },
        {
          id: 'bili-v-120-av1',
          label: '4K 超清',
          height: 2160,
          width: 3840,
          fps: 30,
          bandwidth: 6_400_000,
          mimeType: 'video/mp4',
          codecs: 'av01.0.08M.08',
          codecLabel: 'AV1',
          baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/4k-av1.m4s?sig=3&k=4',
          backupUrls: ['https://upos-hz-mirrorakam.akamaized.net/4k-av1-bak.m4s?sig=3&k=4'],
          initRange: '0-1010',
          indexRange: '1011-2300',
          bilibiliQn: 120,
        },
        {
          id: 'bili-v-80-avc',
          label: '1080P 高清',
          height: 1080,
          width: 1920,
          fps: 30,
          bandwidth: 3_200_000,
          mimeType: 'video/mp4',
          codecs: 'avc1.640032',
          codecLabel: 'H.264',
          baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/1080-avc.m4s?sig=5&k=6',
          backupUrls: [],
          initRange: '0-950',
          indexRange: '951-1900',
          bilibiliQn: 80,
        },
      ],
      audioTracks: [
        {
          id: 'bili-a-30280',
          bandwidth: 192_000,
          mimeType: 'audio/mp4',
          codecs: 'mp4a.40.2',
          baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/a192.m4s?sig=a1&k=b2',
          backupUrls: [],
          initRange: '0-899',
          indexRange: '900-1750',
        },
      ],
    };

    // Simulate a Windows PC without HEVC Video Extension (AVC + AV1 + AAC supported, HEVC rejected)
    const noHevcChecker = (mimeWithCodecs: string) => !mimeWithCodecs.includes('hev1');
    const proxyResolver = (rawUrl: string) =>
      `http://charkle-media.localhost/proxy-video-stream?url=${encodeURIComponent(rawUrl)}&referer=https%3A%2F%2Fwww.bilibili.com`;

    const built = buildDashMpdXml(manifest, proxyResolver, noHevcChecker);
    expect(built).not.toBeNull();
    expect(built!.selectedVideoTracks).toHaveLength(2);
    expect(built!.selectedVideoTracks[0].id).toBe('bili-v-120-av1');
    expect(built!.selectedVideoTracks[1].id).toBe('bili-v-80-avc');
    expect(built!.xml).toContain('mediaPresentationDuration="PT185.000S"');
    expect(built!.xml).toContain('codecs="av01.0.08M.08"');
    expect(built!.xml).toContain('codecs="avc1.640032"');
    expect(built!.xml).not.toContain('hev1.1.6.L150.90');
    expect(built!.xml).toContain('akamaized.net');
    expect(built!.xml).toContain('&amp;referer=');
    expect(built!.xml).toContain('<SegmentBase indexRange="1011-2300">');
    expect(built!.xml).toContain('<Initialization range="0-1010"/>');

    // If audio codec isn't supported at all on a non-silent manifest, bail out cleanly so fallback runs
    const videoOnlySupport = (mime: string) => mime.startsWith('video/');
    expect(buildDashMpdXml(manifest, proxyResolver, videoOnlySupport)).toBeNull();

    // Resolution preference picker selects exact or closest lower tier
    expect(pickPreferredTrackIndex([2160, 1080, 720, 480], 'auto')).toBe(0);
    expect(pickPreferredTrackIndex([2160, 1080, 720, 480], '1080')).toBe(1);
    expect(pickPreferredTrackIndex([2160, 1080, 720, 480], '720')).toBe(2);
    expect(pickPreferredTrackIndex([2160, 1080], '480')).toBe(1);
  });

  it('replaces native browser controls with Charkle Fluent 2 controls, switches multi-resolution progressive streams while preserving playhead, and supports speed & container fullscreen', async () => {
    const asset = makeVideoBookmark({
      id: 'DOUYIN-MULTI-01',
      sourceURL: 'https://www.douyin.com/video/7400000000000000001',
      sourceDomain: 'www.douyin.com',
      richMetadata: {
        socialPost: {
          platform: 'douyin',
          authorName: '特效师',
          authorHandle: '@vfx',
          bodyText: '多清晰度在线播放演示',
          mediaURLs: [],
          mediaThumbnailURLs: [],
          attachments: [
            {
              id: 'dy-0',
              kind: 'video',
              url: 'https://v26-web.douyinvod.com/stream-1080.mp4',
              thumbnailURL: null,
            },
          ],
          hasVideo: true,
          originalURL: 'https://www.douyin.com/video/7400000000000000001',
          videoDurationSeconds: 60,
        },
      },
    });
    mock.seedAssets([asset]);
    mock.mockPlaybackPlans[asset.id] = {
      platform: 'douyin',
      directStreams: [
        {
          id: 'dy:1080',
          url: 'https://v26-web.douyinvod.com/stream-1080.mp4',
          httpHeaders: { Referer: 'https://www.douyin.com/' },
          isHls: false,
          label: '1080P 高清',
          height: 1080,
          codec: 'H.264',
        },
        {
          id: 'dy:720',
          url: 'https://v26-web.douyinvod.com/stream-720.mp4',
          httpHeaders: { Referer: 'https://www.douyin.com/' },
          isHls: false,
          label: '720P 高清',
          height: 720,
          codec: 'H.264',
        },
      ],
      embedPlayer: null,
      watchUrl: 'https://www.douyin.com/video/7400000000000000001',
    };
    useLibraryStore.setState({ assets: [asset], allAssets: [asset] });

    render(<SocialPostViewer asset={asset} />);

    const videoEl = (await screen.findByTestId('streaming-native-video')) as HTMLVideoElement;
    // Custom Fluent 2 player replaces native browser controls
    expect(videoEl.hasAttribute('controls')).toBe(false);
    expect(videoEl.getAttribute('src')).toBe('https://v26-web.douyinvod.com/stream-1080.mp4');
    expect(screen.getByTestId('charkle-player-controls')).toBeInTheDocument();

    // Advance playhead to 23s, switch quality 1080P -> 720P
    Object.defineProperty(videoEl, 'currentTime', {
      configurable: true,
      writable: true,
      value: 23,
    });
    Object.defineProperty(videoEl, 'duration', { configurable: true, value: 60 });

    const qualityBtn = screen.getByTestId('charkle-player-quality-btn');
    expect(qualityBtn.textContent).toContain('1080P');
    fireEvent.click(qualityBtn);

    const qualityMenu = screen.getByTestId('charkle-player-quality-menu');
    expect(qualityMenu).toHaveAttribute('data-charkle-popover-open', 'true');
    fireEvent.click(screen.getByTestId('quality-option-prog-1'));

    expect(videoEl.getAttribute('src')).toBe('https://v26-web.douyinvod.com/stream-720.mp4');
    expect(loadPreferredStreamQuality()).toBe('720');
    expect(screen.getByTestId('charkle-player-quality-btn').textContent).toContain('720P');

    // Simulate metadata load on switched stream -> playhead restored seamlessly to 23s
    videoEl.currentTime = 0;
    fireEvent(videoEl, new Event('loadedmetadata'));
    expect(videoEl.currentTime).toBe(23);

    // Playback speed menu updates video.playbackRate
    fireEvent.click(screen.getByTestId('charkle-player-speed-btn'));
    fireEvent.click(screen.getByTestId('speed-option-1.5'));
    expect(videoEl.playbackRate).toBe(1.5);
    expect(screen.getByTestId('charkle-player-speed-btn').textContent).toBe('1.5x');

    // Fullscreen requests fullscreen on the player stage container (keeps custom HUD visible!)
    const stageEl = screen.getByTestId('streaming-charkle-player-stage');
    const requestFsSpy = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(stageEl, 'requestFullscreen', {
      configurable: true,
      value: requestFsSpy,
    });
    fireEvent.click(screen.getByTestId('charkle-player-fullscreen-btn'));
    expect(requestFsSpy).toHaveBeenCalledTimes(1);
  });

  it('surfaces Bilibili login-locked HD tiers inside the player quality menu and unlocks playback in place after login', async () => {
    const biliAsset = makeVideoBookmark({ id: 'BILI-LOGIN-UNLOCK-01' });
    mock.seedAssets([biliAsset]);
    mock.mockPlaybackPlans[biliAsset.id] = {
      platform: 'bilibili',
      account: {
        platform: 'bilibili',
        signedIn: false,
        isVip: false,
        cookieCount: 0,
      },
      directStreams: [
        {
          id: 'bili:durl:0',
          url: 'https://upos-sz-mirrorcos.bilivideo.com/v480.mp4',
          httpHeaders: { Referer: 'https://www.bilibili.com/video/BV1GJ411x7h7' },
          isHls: false,
          label: '480P 清晰',
          height: 480,
          codec: 'H.264',
        },
      ],
      lockedQualities: [
        {
          id: 'bili:locked:120',
          label: '4K 超清',
          height: 2160,
          badge: '需登录',
          requiresLogin: true,
          requiresVip: true,
          bilibiliQn: 120,
        },
        {
          id: 'bili:locked:80',
          label: '1080P 高清',
          height: 1080,
          badge: '需登录',
          requiresLogin: true,
          requiresVip: false,
          bilibiliQn: 80,
        },
      ],
      embedPlayer: null,
      watchUrl: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    };
    useLibraryStore.setState({ assets: [biliAsset], allAssets: [biliAsset] });

    const openLoginSpy = vi.spyOn(mock, 'videoAuthOpenLogin').mockResolvedValue(undefined);
    const checkSessionSpy = vi.spyOn(mock, 'videoAuthCheckSession').mockResolvedValue({
      platform: 'bilibili',
      signedIn: true,
      displayName: '测试UP主',
      isVip: false,
      cookieCount: 4,
    });

    render(<SocialPostViewer asset={biliAsset} />);

    await screen.findByTestId('streaming-native-video');
    fireEvent.click(screen.getByTestId('charkle-player-quality-btn'));

    expect(screen.getByTestId('quality-locked-bili:locked:120')).toBeInTheDocument();
    expect(screen.getByTestId('quality-locked-bili:locked:80')).toBeInTheDocument();

    // Clicking the in-player login CTA opens Bilibili WebView2 login and shows wait banner
    fireEvent.click(screen.getByTestId('quality-menu-login-btn'));
    expect(openLoginSpy).toHaveBeenCalledWith('bilibili', false);
    const banner = await screen.findByTestId('streaming-login-wait-banner');
    expect(banner.textContent).toContain('Bilibili');

    // Update mock plan to return unlocked 1080P stream after login
    mock.mockPlaybackPlans[biliAsset.id] = {
      platform: 'bilibili',
      account: {
        platform: 'bilibili',
        signedIn: true,
        displayName: '测试UP主',
        isVip: false,
        cookieCount: 4,
      },
      directStreams: [
        {
          id: 'bili:1080',
          url: 'https://upos-sz-mirrorcos.bilivideo.com/v1080.mp4',
          httpHeaders: { Referer: 'https://www.bilibili.com/video/BV1GJ411x7h7' },
          isHls: false,
          label: '1080P 高清',
          height: 1080,
          codec: 'H.264',
        },
      ],
      lockedQualities: [
        {
          id: 'bili:locked:120',
          label: '4K 超清',
          height: 2160,
          badge: '需大会员',
          requiresLogin: false,
          requiresVip: true,
          bilibiliQn: 120,
        },
      ],
      embedPlayer: null,
      watchUrl: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    };

    fireEvent.click(screen.getByText('刷新画质'));
    await waitFor(() => {
      expect(checkSessionSpy).toHaveBeenCalledWith('bilibili');
      expect(screen.getByTestId('streaming-native-video').getAttribute('src')).toBe(
        'https://upos-sz-mirrorcos.bilivideo.com/v1080.mp4',
      );
    });
    expect(screen.getByTestId('charkle-player-quality-btn').textContent).toContain('1080P');
  });

  it('uses the same Fluent 2 player shell for standalone local .video assets and closes open player menus on Escape without dismissing Quick Look', () => {
    const localVideo = makeVideoBookmark({
      id: 'LOCAL-UNIFIED-01',
      mediaKind: 'video',
      mimeType: 'video/mp4',
      title: '本地参考样片.mp4',
      fileName: 'sample-ref.mp4',
      sourceURL: null,
      sourceDomain: null,
      richMetadata: null,
      pixelWidth: 3840,
      pixelHeight: 2160,
      durationSeconds: 45,
    });
    mock.seedAssets([localVideo]);
    useLibraryStore.setState({ assets: [localVideo], allAssets: [localVideo] });
    useCoordinatorStore.setState({ quickLookAssetId: localVideo.id, inspectorOpen: true });

    render(<QuickLookOverlay />);

    const localEl = screen.getByTestId('quicklook-local-video') as HTMLVideoElement;
    expect(localEl.hasAttribute('controls')).toBe(false);
    expect(screen.getByTestId('charkle-player-controls')).toBeInTheDocument();
    expect(screen.getByTestId('charkle-player-quality-btn').textContent).toContain('4K · 本地');

    // Open speed menu, press Escape -> menu closes, Quick Look stays open!
    fireEvent.click(screen.getByTestId('charkle-player-speed-btn'));
    expect(screen.getByTestId('charkle-player-speed-menu')).toHaveAttribute(
      'data-charkle-popover-open',
      'true',
    );
    fireEvent.keyDown(screen.getByTestId('quicklook-local-video-player-stage'), {
      key: 'Escape',
      code: 'Escape',
    });
    expect(screen.queryByTestId('charkle-player-speed-menu')).toBeNull();
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(localVideo.id);
  });

  it('auto-falls back from stalled Bilibili progressive streams to backup mirror then official web player, while skipping unplayable FLV', async () => {
    const biliAsset = makeVideoBookmark({ id: 'BILI-STALL-FALLBACK-01' });
    mock.seedAssets([biliAsset]);
    mock.mockPlaybackPlans[biliAsset.id] = {
      platform: 'bilibili',
      directStreams: [
        {
          id: 'bili:flv:0',
          url: 'https://upos-sz-mirrorcos.bilivideo.com/legacy.flv',
          httpHeaders: { Referer: 'https://www.bilibili.com/video/BV1GJ411x7h7' },
          isHls: false,
          label: '720P FLV',
          height: 720,
          streamInfo: {
            containerFormat: 'FLV',
            mimeType: 'video/x-flv',
          },
        },
        {
          id: 'bili:durl:0',
          url: 'https://upos-sz-mirrorcos.bilivideo.com/primary-720.mp4',
          httpHeaders: { Referer: 'https://www.bilibili.com/video/BV1GJ411x7h7' },
          isHls: false,
          label: '720P 高清',
          height: 720,
          codec: 'H.264',
        },
        {
          id: 'bili:durl:1',
          url: 'https://cn-gdgz-ct-01-12.bilivideo.com/backup-720.mp4',
          httpHeaders: { Referer: 'https://www.bilibili.com/video/BV1GJ411x7h7' },
          isHls: false,
          label: '720P 高清',
          height: 720,
          codec: 'H.264',
        },
      ],
      embedPlayer: {
        url: 'https://player.bilibili.com/player.html?bvid=BV1GJ411x7h7&cid=998877&autoplay=0',
        referer: 'https://www.bilibili.com/',
        useIframeWrapper: true,
        embedHtml: '<iframe src="https://player.bilibili.com/player.html"></iframe>',
      },
      watchUrl: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    };
    useLibraryStore.setState({ assets: [biliAsset], allAssets: [biliAsset] });

    render(
      <QuickLookStreamingVideoView
        assetId={biliAsset.id}
        playbackKey={`${biliAsset.id}:stall`}
        coverAlt={biliAsset.title}
        watchUrl={biliAsset.sourceURL}
        openActionLabel="打开 B站"
        debounceMs={0}
        bufferingTimeoutMs={60}
      />,
    );

    // Unplayable FLV is skipped automatically; starts on primary MP4
    const videoEl = (await screen.findByTestId('streaming-native-video')) as HTMLVideoElement;
    expect(videoEl.getAttribute('src')).toBe(
      'https://upos-sz-mirrorcos.bilivideo.com/primary-720.mp4',
    );
    Object.defineProperty(videoEl, 'paused', { configurable: true, value: false });

    // Simulate stalled buffering on primary mirror -> watchdog advances to backup mirror
    fireEvent(videoEl, new Event('waiting'));
    await waitFor(() => {
      expect(screen.getByTestId('streaming-native-video').getAttribute('src')).toBe(
        'https://cn-gdgz-ct-01-12.bilivideo.com/backup-720.mp4',
      );
    });

    // Simulate stalled buffering on backup mirror too -> watchdog auto-falls back to web player
    const backupEl = screen.getByTestId('streaming-native-video') as HTMLVideoElement;
    Object.defineProperty(backupEl, 'paused', { configurable: true, value: false });
    fireEvent(backupEl, new Event('stalled'));

    const iframe = await screen.findByTestId('streaming-embed-iframe');
    expect(iframe.getAttribute('src')).toContain('player.bilibili.com/player.html');
    expect(
      useCoordinatorStore
        .getState()
        .toasts.some((t) => t.message.includes('已自动切换至网页播放器')),
    ).toBe(true);
  });

  it('clears the buffering watchdog cleanly once playback resumes and does not falsely fall back', async () => {
    const biliAsset = makeVideoBookmark({ id: 'BILI-STALL-RECOVER-01' });
    mock.seedAssets([biliAsset]);
    mock.mockPlaybackPlans[biliAsset.id] = {
      platform: 'bilibili',
      directStreams: [
        {
          id: 'bili:durl:0',
          url: 'https://upos-sz-mirrorcos.bilivideo.com/healthy-720.mp4',
          httpHeaders: { Referer: 'https://www.bilibili.com/video/BV1GJ411x7h7' },
          isHls: false,
          label: '720P 高清',
          height: 720,
          codec: 'H.264',
        },
      ],
      embedPlayer: {
        url: 'https://player.bilibili.com/player.html?bvid=BV1GJ411x7h7&cid=998877&autoplay=0',
        referer: 'https://www.bilibili.com/',
        useIframeWrapper: true,
        embedHtml: '<iframe src="https://player.bilibili.com/player.html"></iframe>',
      },
      watchUrl: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    };
    useLibraryStore.setState({ assets: [biliAsset], allAssets: [biliAsset] });

    render(
      <QuickLookStreamingVideoView
        assetId={biliAsset.id}
        playbackKey={`${biliAsset.id}:recover`}
        coverAlt={biliAsset.title}
        watchUrl={biliAsset.sourceURL}
        openActionLabel="打开 B站"
        debounceMs={0}
        bufferingTimeoutMs={80}
      />,
    );

    const videoEl = (await screen.findByTestId('streaming-native-video')) as HTMLVideoElement;
    Object.defineProperty(videoEl, 'paused', { configurable: true, value: false });

    // Brief buffering followed quickly by playing clears watchdog
    fireEvent(videoEl, new Event('waiting'));
    fireEvent(videoEl, new Event('playing'));

    await new Promise((resolve) => setTimeout(resolve, 140));
    expect(screen.getByTestId('streaming-native-video')).toBeInTheDocument();
    expect(screen.queryByTestId('streaming-embed-iframe')).toBeNull();
  });
});
