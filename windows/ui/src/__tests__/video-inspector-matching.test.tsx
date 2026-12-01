import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { InspectorView } from '../features/inspector/InspectorView';
import { QuickLookStreamingVideoView } from '../features/quicklook/QuickLookStreamingVideoView';
import { SocialPostViewer } from '../features/quicklook/SocialPostViewer';
import { useCoordinatorStore, useLibraryStore } from '../stores';
import type { AssetRecord } from '../types/domain';

function makeAsset(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? 'VIDEO-INSPECTOR-01',
    contentHash: 'hash-video-inspector',
    folderID: null,
    mediaKind: 'webBookmark',
    mimeType: 'text/markdown',
    title: '【本家投稿】分かっちゃいないね / monet feat. 花隈千冬',
    fileName: 'bili-mv.md',
    notes: '',
    tags: [],
    suggestedTags: [],
    rating: 0,
    pixelWidth: 1280,
    pixelHeight: 720,
    fileSizeBytes: 233,
    durationSeconds: 237,
    sourceURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    sourceDomain: 'www.bilibili.com',
    dominantColors: [{ hex: '#555A64', l: 38, a: 2, b: -6, proportion: 0.7 }],
    waveformPeaks: [],
    pinnedOffline: false,
    isLocalOriginalCached: true,
    isTrashed: false,
    createdAt: 1000,
    updatedAt: 1000,
    updatedHLC: 1,
    ...overrides,
  };
}

function makeBilibiliBookmarkAsset(id = 'BILI-STREAM-INSPECTOR'): AssetRecord {
  return makeAsset({
    id,
    richMetadata: {
      socialPost: {
        platform: 'bilibili',
        authorName: 'monet_vocaloid',
        authorHandle: 'UP 3707030695053439',
        publishedAtText: '2026-08-14',
        bodyText: 'Original MV',
        articleTitle: '【本家投稿】分かっちゃいないね / monet feat. 花隈千冬',
        mediaURLs: ['https://i0.hdslb.com/bfs/archive/demo-cover.jpg'],
        mediaThumbnailURLs: ['https://i0.hdslb.com/bfs/archive/demo-cover.jpg'],
        attachments: [
          {
            id: 'bili-0',
            kind: 'video',
            url: 'https://www.bilibili.com/video/BV1GJ411x7h7',
            thumbnailURL: 'https://i0.hdslb.com/bfs/archive/demo-cover.jpg',
          },
        ],
        hasVideo: true,
        originalURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
        videoDurationSeconds: 237,
        videoID: 'BV1GJ411x7h7',
        videoCID: 123456,
      },
    },
  });
}

describe('Video Inspector live matching & rich technical metadata', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    mock = new InMemoryMockTransport(false);
    setTransport(mock);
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
      lastSelectedAssetId: null,
      quickLookAssetId: null,
      inspectorOpen: true,
      inspectorExpandedGroups: ['overview', 'specsAndParams'],
      activeVideoPlayback: null,
      streamVideoMetadataByUrl: {},
      cachedVideoMetadataByAssetId: {},
      toasts: [],
    });
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('auto-matches live Bilibili streaming video in Inspector instead of showing 233 B stub / 横图 cover info', async () => {
    const bili = makeBilibiliBookmarkAsset();
    const streamUrl = 'https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/demo-720p.mp4';
    mock.seedAssets([bili]);
    mock.mockPlaybackPlans[bili.id] = {
      platform: 'bilibili',
      directStreams: [
        {
          id: 'bili:durl:0',
          url: streamUrl,
          httpHeaders: { Referer: 'https://www.bilibili.com/video/BV1GJ411x7h7' },
          isHls: false,
          label: '高清 720P',
          height: 720,
          codec: 'H.264',
          bitrate: 1_500_000,
          streamInfo: {
            containerFormat: 'MP4',
            mimeType: 'video/mp4',
            height: 720,
            durationSeconds: 236,
            fileSizeBytes: 44_250_000,
            overallBitrateBps: 1_500_000,
            videoCodec: 'H.264',
            qualityLabel: '高清 720P',
          },
        },
      ],
      embedPlayer: {
        url: 'https://player.bilibili.com/player.html?bvid=BV1GJ411x7h7&cid=123456&page=1',
        referer: 'https://www.bilibili.com/video/BV1GJ411x7h7',
        userAgent: null,
        useIframeWrapper: false,
        embedHtml: '',
      },
      watchUrl: 'https://www.bilibili.com/video/BV1GJ411x7h7',
      videoMetadata: {
        containerFormat: 'MP4',
        width: 1920,
        height: 1080,
        durationSeconds: 236,
        videoCodec: 'H.264',
        videoBitrateBps: 3_200_000,
        audioCodec: 'AAC',
        audioBitrateBps: 192_000,
        frameRate: 30,
        qualityLabel: '高清 1080P',
      },
    };
    useLibraryStore.setState({ assets: [bili], allAssets: [bili] });

    render(
      <div>
        <QuickLookStreamingVideoView
          assetId={bili.id}
          playbackKey={bili.id}
          coverAlt={bili.title}
          fallbackDurationSeconds={237}
          watchUrl={bili.sourceURL}
          openActionLabel="在 B 站打开"
          debounceMs={0}
        />
        <InspectorView pinnedAsset={bili} isQuickLookHosted />
      </div>,
    );

    // Wait for playback plan to resolve & mount Tier 1 video player
    const videoEl = (await screen.findByTestId('streaming-native-video')) as HTMLVideoElement;

    await waitFor(() => {
      expect(screen.getByTestId('inspector-video-live-match-badge')).toHaveTextContent(
        '当前视频 · 在线流式播放',
      );
    });

    // Must NOT show cover "横图" or bookmark stub "233 B"
    expect(screen.queryByText(/横图/)).toBeNull();
    expect(screen.queryByText('233 B')).toBeNull();
    expect(screen.getByText('视频格式')).toBeInTheDocument();
    expect(screen.getByText('视频编码')).toBeInTheDocument();
    expect(screen.getByText('视频码率')).toBeInTheDocument();
    expect(screen.getByText('H.264')).toBeInTheDocument();
    expect(screen.getByText('1.50 Mbps')).toBeInTheDocument();
    expect(screen.getByText(/MB \(在线流\)/)).toBeInTheDocument();

    // Simulate decoded <video> loadedmetadata arriving with true 1920x1080 dimensions
    Object.defineProperty(videoEl, 'videoWidth', { value: 1920, configurable: true });
    Object.defineProperty(videoEl, 'videoHeight', { value: 1080, configurable: true });
    Object.defineProperty(videoEl, 'duration', { value: 236, configurable: true });
    fireEvent.loadedMetadata(videoEl);

    await waitFor(() => {
      expect(screen.getByText('1920 × 1080 (1080P · 16:9 横屏)')).toBeInTheDocument();
    });

    // Simulate backend stream proxy sniffing richer container metadata (HEVC 10-bit 60fps + audio)
    act(() => {
      useCoordinatorStore.getState().recordStreamVideoMetadata(streamUrl, {
        containerFormat: 'MP4',
        videoProfile: 'Main 10',
        bitDepth: 10,
        frameRate: 60,
        colorSpace: 'HDR10 (BT.2020)',
        audioCodec: 'AAC',
        audioBitrateBps: 192_000,
        audioSampleRate: 48_000,
        audioChannels: 2,
      });
    });

    await waitFor(() => {
      expect(screen.getByText('60 fps')).toBeInTheDocument();
      expect(screen.getByText('AAC · 192 kbps · 48 kHz · 立体声')).toBeInTheDocument();
      expect(screen.getByText('HDR10 (BT.2020)')).toBeInTheDocument();
    });

    // Toggling to Tier 2 embed player updates live playback mode badge to 网页播放器
    fireEvent.click(screen.getByTestId('streaming-toggle-mode-btn'));
    await waitFor(() => {
      expect(screen.getByTestId('inspector-video-live-match-badge')).toHaveTextContent(
        '当前视频 · 网页播放器',
      );
    });
  });

  it('never displays 横图 or 233 B stub size for an unplayed online video bookmark in main gallery', () => {
    const bili = makeBilibiliBookmarkAsset('BILI-UNPLAYED-01');
    mock.seedAssets([bili]);
    useLibraryStore.setState({ assets: [bili], allAssets: [bili] });
    useCoordinatorStore.setState({ selectedAssetIds: [bili.id], lastSelectedAssetId: bili.id });

    render(<InspectorView />);

    expect(screen.queryByText(/横图/)).toBeNull();
    expect(screen.queryByText('233 B')).toBeNull();
    expect(screen.getByText('封面尺寸')).toBeInTheDocument();
    expect(screen.getByText('1280 × 720')).toBeInTheDocument();
    expect(screen.getByText('在线流（未下载）')).toBeInTheDocument();
  });

  it('displays persisted local video specs and lazily hydrates legacy local videos missing detailed metadata', async () => {
    const localVideo = makeAsset({
      id: 'LOCAL-VIDEO-01',
      mediaKind: 'video',
      mimeType: 'video/mp4',
      title: 'Render Pass 4K',
      fileName: 'render-pass-4k.mp4',
      pixelWidth: 3840,
      pixelHeight: 2160,
      fileSizeBytes: 52_428_800,
      durationSeconds: 42,
      sourceURL: null,
      sourceDomain: null,
      richMetadata: {},
    });
    const hydrated: AssetRecord = {
      ...localVideo,
      richMetadata: {
        videoMetadata: {
          containerFormat: 'MP4',
          mimeType: 'video/mp4',
          width: 3840,
          height: 2160,
          durationSeconds: 42,
          fileSizeBytes: 52_428_800,
          overallBitrateBps: 9_986_438,
          videoCodec: 'HEVC',
          videoProfile: 'Main 10',
          videoBitrateBps: 9_600_000,
          frameRate: 59.94,
          bitDepth: 10,
          colorSpace: 'BT.709',
          audioCodec: 'AAC',
          audioBitrateBps: 256_000,
          audioSampleRate: 48_000,
          audioChannels: 2,
        },
      },
    };
    const hydrateSpy = vi.spyOn(mock, 'hydrateVideoMetadata').mockResolvedValue(hydrated);
    mock.seedAssets([localVideo]);
    useLibraryStore.setState({ assets: [localVideo], allAssets: [localVideo] });
    useCoordinatorStore.setState({
      selectedAssetIds: [localVideo.id],
      lastSelectedAssetId: localVideo.id,
    });

    render(<InspectorView />);

    await waitFor(() => {
      expect(hydrateSpy).toHaveBeenCalledWith(localVideo.id);
    });
    await waitFor(() => {
      expect(screen.getByText('3840 × 2160 (4K · 16:9 横屏)')).toBeInTheDocument();
      expect(screen.getByText('HEVC (Main 10) · 10-bit')).toBeInTheDocument();
      expect(screen.getByText('9.60 Mbps')).toBeInTheDocument();
      expect(screen.getByText('59.94 fps')).toBeInTheDocument();
      expect(screen.getByText('AAC · 256 kbps · 48 kHz · 立体声')).toBeInTheDocument();
    });
  });

  it('switches Inspector specs to match whichever inline video attachment is played in a multi-video social post', async () => {
    const xPost = makeAsset({
      id: 'X-MULTI-VIDEO-01',
      title: 'Two-clip motion study',
      fileName: 'x-post.md',
      sourceURL: 'https://x.com/studio/status/12345',
      sourceDomain: 'x.com',
      durationSeconds: null,
      richMetadata: {
        socialPost: {
          platform: 'x',
          authorName: 'Motion Lab',
          authorHandle: '@motionlab',
          bodyText: 'Clip 1 and Clip 2 comparison',
          mediaURLs: [],
          mediaThumbnailURLs: [],
          attachments: [
            {
              id: 'clip-1',
              kind: 'video',
              url: 'https://video.twimg.com/ext_tw_video/1/vid/720x1280/clip1.mp4',
              thumbnailURL: 'https://pbs.twimg.com/thumb1.jpg',
            },
            {
              id: 'clip-2',
              kind: 'video',
              url: 'https://video.twimg.com/ext_tw_video/2/vid/1920x1080/clip2.mp4',
              thumbnailURL: 'https://pbs.twimg.com/thumb2.jpg',
            },
          ],
          hasVideo: true,
          originalURL: 'https://x.com/studio/status/12345',
        },
      },
    });
    mock.seedAssets([xPost]);
    useLibraryStore.setState({ assets: [xPost], allAssets: [xPost] });

    const { container } = render(
      <div>
        <SocialPostViewer asset={xPost} />
        <InspectorView pinnedAsset={xPost} isQuickLookHosted />
      </div>,
    );

    const videos = container.querySelectorAll('video');
    expect(videos.length).toBe(2);

    // Pre-populate proxy-sniffed metadata for clip #2
    act(() => {
      useCoordinatorStore
        .getState()
        .recordStreamVideoMetadata('https://video.twimg.com/ext_tw_video/2/vid/1920x1080/clip2.mp4', {
          containerFormat: 'MP4',
          videoCodec: 'H.264',
          videoBitrateBps: 4_200_000,
          frameRate: 60,
          fileSizeBytes: 12_500_000,
        });
    });

    // Play clip #2 and fire its metadata
    const clip2 = videos[1] as HTMLVideoElement;
    Object.defineProperty(clip2, 'videoWidth', { value: 1920, configurable: true });
    Object.defineProperty(clip2, 'videoHeight', { value: 1080, configurable: true });
    Object.defineProperty(clip2, 'duration', { value: 18, configurable: true });
    fireEvent.loadedMetadata(clip2);
    fireEvent.play(clip2);

    await waitFor(() => {
      expect(screen.getByTestId('inspector-video-live-match-badge')).toHaveTextContent(
        '当前视频 · 内嵌视频 #2',
      );
      expect(screen.getByText('1920 × 1080 (1080P · 16:9 横屏)')).toBeInTheDocument();
      expect(screen.getByText('4.20 Mbps')).toBeInTheDocument();
      expect(screen.getByText('60 fps')).toBeInTheDocument();
    });
  });
});
