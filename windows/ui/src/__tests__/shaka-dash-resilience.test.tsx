import { act, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { QuickLookStreamingVideoView } from '../features/quicklook/QuickLookStreamingVideoView';
import { useCoordinatorStore, useLibraryStore } from '../stores';
import type { AssetRecord, VideoDashManifest } from '../types/domain';

interface MockShakaState {
  configs: Array<Record<string, unknown>>;
  listeners: Record<string, Array<(evt: unknown) => void>>;
  loadImpl: (uri: string) => Promise<void>;
  destroyedCount: number;
}

const mockShakaState: MockShakaState = {
  configs: [],
  listeners: {},
  loadImpl: async () => {},
  destroyedCount: 0,
};

vi.mock('shaka-player', () => {
  class MockShakaPlayer {
    static isBrowserSupported() {
      return true;
    }

    configure(cfg: Record<string, unknown>) {
      mockShakaState.configs.push(cfg);
      return true;
    }

    getNetworkingEngine() {
      return {
        registerRequestFilter: vi.fn(),
      };
    }

    addEventListener(type: string, listener: (evt: unknown) => void) {
      mockShakaState.listeners[type] = mockShakaState.listeners[type] ?? [];
      mockShakaState.listeners[type].push(listener);
    }

    removeEventListener(type: string, listener: (evt: unknown) => void) {
      mockShakaState.listeners[type] = (mockShakaState.listeners[type] ?? []).filter(
        (fn) => fn !== listener,
      );
    }

    async attach() {}

    async load(uri: string) {
      await mockShakaState.loadImpl(uri);
    }

    getVariantTracks() {
      return [
        {
          id: 1,
          active: true,
          height: 1080,
          width: 1920,
          frameRate: 30,
          bandwidth: 3_200_000,
          videoCodec: 'avc1.640032',
          audioCodec: 'mp4a.40.2',
          originalVideoId: 'bili-v-80-c7-0',
        },
      ];
    }

    selectVariantTrack() {}

    async unload() {}

    async destroy() {
      mockShakaState.destroyedCount += 1;
    }
  }

  return {
    default: {
      polyfill: { installAll: vi.fn() },
      Player: MockShakaPlayer,
    },
  };
});

function makeBiliDashManifest(): VideoDashManifest {
  return {
    durationMs: 120_000,
    minBufferTimeMs: 1500,
    httpHeaders: {
      Referer: 'https://www.bilibili.com/video/BV1GJ411x7h7',
      'User-Agent': 'Mozilla/5.0',
    },
    videoTracks: [
      {
        id: 'bili-v-80-c7-0',
        label: '1080P 高清',
        height: 1080,
        width: 1920,
        fps: 30,
        bandwidth: 3_200_000,
        mimeType: 'video/mp4',
        codecs: 'avc1.640032',
        codecLabel: 'H.264',
        baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/v1080.m4s?os=upos',
        backupUrls: [
          'https://cn-gdgz-ct-01-12.bilivideo.com/upgcxcode/v1080.m4s?os=bcache',
          'https://xy112.mcdn.bilivideo.cn:4483/v1/resource/v1080.m4s?os=mcdn',
        ],
        initRange: '0-999',
        indexRange: '1000-2000',
        bilibiliQn: 80,
      },
    ],
    audioTracks: [
      {
        id: 'bili-a-30280-0',
        bandwidth: 192_000,
        mimeType: 'audio/mp4',
        codecs: 'mp4a.40.2',
        baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/a192.m4s?os=upos',
        backupUrls: [],
        initRange: '0-500',
        indexRange: '501-1200',
      },
    ],
  };
}

function makeBiliAsset(id: string): AssetRecord {
  return {
    id,
    contentHash: `hash-${id}`,
    folderID: null,
    mediaKind: 'webBookmark',
    mimeType: 'text/markdown',
    title: 'B站 DASH 测试视频',
    fileName: 'bili.md',
    notes: '',
    tags: [],
    suggestedTags: [],
    rating: 0,
    pixelWidth: 1920,
    pixelHeight: 1080,
    fileSizeBytes: 512,
    durationSeconds: 120,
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
        authorName: '测试UP',
        authorHandle: 'UP 100',
        bodyText: 'DASH 测试',
        articleTitle: 'B站 DASH 测试视频',
        mediaURLs: [],
        mediaThumbnailURLs: [],
        attachments: [],
        hasVideo: true,
        originalURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
        videoDurationSeconds: 120,
        videoID: 'BV1GJ411x7h7',
        videoCID: 998877,
      },
    },
  };
}

describe('Shaka DASH resilience for Bilibili streaming', () => {
  let mock: InMemoryMockTransport;
  const originalMediaSource = (window as Window & { MediaSource?: unknown }).MediaSource;
  const originalCreateObjectURL = URL.createObjectURL;
  const originalRevokeObjectURL = URL.revokeObjectURL;

  beforeEach(() => {
    window.localStorage.clear();
    mockShakaState.configs = [];
    mockShakaState.listeners = {};
    mockShakaState.loadImpl = async () => {};
    mockShakaState.destroyedCount = 0;

    (window as Window & { MediaSource?: unknown }).MediaSource = {
      isTypeSupported: () => true,
    };
    URL.createObjectURL = vi.fn(() => 'blob:http://tauri.localhost/mock-mpd');
    URL.revokeObjectURL = vi.fn();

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
    (window as Window & { MediaSource?: unknown }).MediaSource = originalMediaSource;
    URL.createObjectURL = originalCreateObjectURL;
    URL.revokeObjectURL = originalRevokeObjectURL;
    vi.restoreAllMocks();
  });

  it('configures manifest & streaming retries for all 3 Bilibili CDN mirrors, refreshes once on 403 during player.load(), and auto-falls back on recoverable network error cascade', async () => {
    const asset = makeBiliAsset('BILI-SHAKA-403');
    mock.seedAssets([asset]);
    mock.mockPlaybackPlans[asset.id] = {
      platform: 'bilibili',
      dashManifest: makeBiliDashManifest(),
      directStreams: [],
      embedPlayer: {
        url: 'https://player.bilibili.com/player.html?bvid=BV1GJ411x7h7&cid=998877&autoplay=0',
        referer: 'https://www.bilibili.com/',
        useIframeWrapper: true,
        embedHtml: '<iframe src="https://player.bilibili.com/player.html"></iframe>',
      },
      watchUrl: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    };
    const resolveSpy = vi.spyOn(mock, 'resolveVideoPlaybackPlan');

    // First load() rejects with HTTP 403 (expired signed CDN URL); second load() succeeds.
    let loadAttempts = 0;
    mockShakaState.loadImpl = async () => {
      loadAttempts += 1;
      if (loadAttempts === 1) {
        throw { code: 1001, category: 1, severity: 2, data: ['http://charkle-media.localhost/proxy-video-stream', 403] };
      }
    };

    render(
      <QuickLookStreamingVideoView
        assetId={asset.id}
        playbackKey={`${asset.id}:shaka`}
        coverAlt={asset.title}
        watchUrl={asset.sourceURL}
        openActionLabel="打开 B站"
        debounceMs={0}
      />,
    );

    // 403 during load() triggers automatic playback plan refresh instead of immediately failing DASH
    await waitFor(() => {
      expect(resolveSpy).toHaveBeenCalledTimes(2);
      expect(loadAttempts).toBe(2);
    });

    // Verify Shaka retry & connectionTimeout config covers all 3 Bilibili BaseURLs + buffered proxy
    const initialCfg = mockShakaState.configs[0] as {
      manifest?: { retryParameters?: Record<string, number> };
      streaming?: { retryParameters?: Record<string, number>; bufferingGoal?: number };
    };
    expect(initialCfg.manifest?.retryParameters?.maxAttempts).toBeGreaterThanOrEqual(3);
    expect(initialCfg.manifest?.retryParameters?.connectionTimeout).toBeGreaterThanOrEqual(15_000);
    expect(initialCfg.streaming?.retryParameters?.maxAttempts).toBeGreaterThanOrEqual(3);
    expect(initialCfg.streaming?.retryParameters?.connectionTimeout).toBeGreaterThanOrEqual(15_000);
    expect(mockShakaState.listeners.buffering?.length).toBeGreaterThan(0);

    // Emit 3 RECOVERABLE (severity: 1) network errors before first decoded frame -> bails out cleanly to web player
    const latestErrorHandler =
      mockShakaState.listeners.error?.[mockShakaState.listeners.error.length - 1];
    expect(latestErrorHandler).toBeDefined();
    act(() => {
      for (let i = 0; i < 3; i += 1) {
        latestErrorHandler?.({ detail: { category: 1, code: 1001, severity: 1, data: ['url', 502] } });
      }
    });

    const iframe = await screen.findByTestId('streaming-embed-iframe');
    expect(iframe.getAttribute('src')).toContain('player.bilibili.com/player.html');
    expect(
      useCoordinatorStore
        .getState()
        .toasts.some((t) => t.message.includes('已自动切换至网页播放器')),
    ).toBe(true);
  });
});
