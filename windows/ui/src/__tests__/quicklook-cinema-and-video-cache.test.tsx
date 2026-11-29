import { describe, it, expect, beforeEach, vi } from 'vitest';
import { render, screen, fireEvent, waitFor, within } from '@testing-library/react';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { QuickLookOverlay } from '../features/quicklook/QuickLookOverlay';
import { ErrorBoundary } from '../design-system';
import { BatchActionPill } from '../features/gallery/BatchActionPill';
import { GeneralSettingsPane, LibrarySettingsPane } from '../features/settings/SettingsPanesFoundation';
import { VideoDownloadModal } from '../features/video/VideoDownloadModal';
import { useCoordinatorStore, useLibraryStore, useMoodboardStore, useSyncAIStore } from '../stores';
import {
  classifyQuickLookAssetFormat,
  createDefaultFilterCriteria,
  createDefaultQuickLookPreviewPreferences,
  resolveQuickLookPreviewMode,
  type AssetRecord,
  type VideoClipAnnotation,
} from '../types/domain';

function makeBiliVideoAsset(overrides: Partial<AssetRecord> = {}): AssetRecord {
  const clips: VideoClipAnnotation[] = overrides.richMetadata?.videoClipAnnotations ?? [];
  return {
    id: overrides.id ?? 'BILI-CINEMA-0001',
    contentHash: 'hash-bili-cinema-1',
    folderID: null,
    mediaKind: 'webBookmark',
    mimeType: overrides.mimeType ?? 'video/mp4',
    title: overrides.title ?? '[Gemini 4 Neon] 氪基米眼中的 No title',
    fileName: overrides.fileName ?? 'No title.mp4',
    notes: '测试笔记',
    tags: ['B站'],
    suggestedTags: [],
    rating: 4,
    pixelWidth: 1280,
    pixelHeight: 720,
    fileSizeBytes: overrides.fileSizeBytes ?? 20_866_662,
    durationSeconds: 76,
    dominantColors: [{ hex: '#2A60E0', l: 48, a: 12, b: -54, proportion: 0.6 }],
    waveformPeaks: [],
    sourceURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    sourceDomain: 'www.bilibili.com',
    ocrText: null,
    aiDescription: null,
    richMetadata: {
      socialPost: {
        platform: 'bilibili',
        authorName: '粉猫 FAster',
        authorHandle: 'UP 25740295',
        publishedAtText: '2026-11-20',
        bodyText: '',
        articleTitle: '[Gemini 4 Neon] 氪基米眼中的 No title',
        mediaURLs: [],
        mediaThumbnailURLs: [],
        attachments: [
          {
            id: 'att-video-0',
            kind: 'video',
            url: 'https://www.bilibili.com/video/BV1GJ411x7h7',
            thumbnailURL: null,
          },
        ],
        hasVideo: true,
        videoURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
        originalURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
        videoDurationSeconds: 76,
        videoID: 'BV1GJ411x7h7',
        videoCID: 123456,
      },
      videoClipAnnotations: clips,
      ...(overrides.richMetadata ?? {}),
    },
    driveFileID: null,
    isLocalOriginalCached: true,
    pinnedOffline: overrides.pinnedOffline ?? false,
    isTrashed: false,
    createdAt: 790_000_000,
    updatedAt: 790_000_000,
    updatedHLC: 1,
    ...overrides,
  };
}

function makeImageAsset(id = 'IMG-ASSET-0001'): AssetRecord {
  return {
    id,
    contentHash: `hash-${id}`,
    folderID: null,
    mediaKind: 'image',
    mimeType: 'image/png',
    title: '视觉参考图',
    fileName: 'reference.png',
    notes: '',
    tags: [],
    suggestedTags: [],
    rating: 0,
    pixelWidth: 1920,
    pixelHeight: 1080,
    fileSizeBytes: 512_000,
    durationSeconds: null,
    dominantColors: [{ hex: '#3D5A80', l: 38, a: -4, b: -24, proportion: 0.7 }],
    waveformPeaks: [],
    sourceURL: null,
    sourceDomain: null,
    ocrText: null,
    aiDescription: null,
    richMetadata: null,
    driveFileID: null,
    isLocalOriginalCached: true,
    pinnedOffline: false,
    isTrashed: false,
    createdAt: 790_000_000,
    updatedAt: 790_000_000,
    updatedHLC: 1,
  };
}

function makeLocalVideoAsset(id = 'LOCAL-VID-0001'): AssetRecord {
  return {
    ...makeImageAsset(id),
    mediaKind: 'video',
    mimeType: 'video/mp4',
    title: '本地工程预览.mp4',
    fileName: 'preview.mp4',
    durationSeconds: 42,
    fileSizeBytes: 8_400_000,
  };
}

describe('Quick Look enlarged layout, hide bar, Cinema Mode, per-format settings & video cache release', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    window.localStorage.clear();
    mock = new InMemoryMockTransport(false);
    setTransport(mock);

    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      quickLookAssetId: null,
      quickLookOriginRect: null,
      inspectorOpen: true,
      inspectorWidth: 300,
      inspectorTab: 'info',
      settingsOpen: false,
      quickLookPreviewPrefs: createDefaultQuickLookPreviewPreferences(),
      videoDownloadStoragePolicy: 'temporaryCache',
      toasts: [],
    });
    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      folders: [],
      smartFolders: [],
      tagCounts: [],
      criteria: createDefaultFilterCriteria(),
      bootstrapped: true,
    });
    useMoodboardStore.setState({ boards: [] });
    useSyncAIStore.setState({
      cacheStats: null,
      downloadedVideoCache: [],
      loadingVideoCache: false,
    });
  });

  it('expands the left video detail panel and toggles Cinema Mode via the collapsible hide bar', async () => {
    const bili = makeBiliVideoAsset();
    mock.seedAssets([bili]);
    useLibraryStore.setState({ assets: [bili], allAssets: [bili] });
    useCoordinatorStore.setState({ quickLookAssetId: bili.id, inspectorOpen: true });

    render(<QuickLookOverlay />);

    const overlay = screen.getByTestId('quicklook-overlay');
    const viewer = screen.getByTestId('quicklook-social-viewer');
    const hideBar = screen.getByTestId('quicklook-sidebar-hide-bar');

    expect(overlay.getAttribute('data-preview-mode')).toBe('fillLeft');
    expect(viewer.className).toContain('max-w-[1440px]');
    expect(viewer.className).not.toContain('max-w-[760px]');
    expect(hideBar).toHaveAttribute('aria-expanded', 'true');
    expect(screen.getByTestId('quicklook-inspector-slot').style.width).toBe('300px');

    // Click the right-edge hide bar -> collapses right sidebar and enters Cinema Mode
    fireEvent.click(hideBar);

    await waitFor(() => {
      expect(screen.getByTestId('quicklook-overlay').getAttribute('data-preview-mode')).toBe(
        'cinema',
      );
    });
    expect(screen.getByTestId('quicklook-cinema-badge')).toHaveTextContent('影院模式');
    expect(screen.getByTestId('quicklook-social-viewer').className).toContain('max-w-none');
    expect(screen.getByTestId('quicklook-inspector-slot').style.width).toBe('0px');
    expect(screen.getByTestId('quicklook-sidebar-hide-bar')).toHaveAttribute(
      'aria-expanded',
      'false',
    );

    // Clicking the hide bar again restores Fill-Left mode and expands the right sidebar
    fireEvent.click(screen.getByTestId('quicklook-sidebar-hide-bar'));
    await waitFor(() => {
      expect(screen.getByTestId('quicklook-overlay').getAttribute('data-preview-mode')).toBe(
        'fillLeft',
      );
    });
    expect(screen.getByTestId('quicklook-inspector-slot').style.width).toBe('300px');
  });

  it('supports global default and per-format Quick Look preview mode rules in Settings', async () => {
    const bili = makeBiliVideoAsset();
    const img = makeImageAsset();
    const localVid = makeLocalVideoAsset();

    expect(classifyQuickLookAssetFormat(bili)).toBe('videoBookmark');
    expect(classifyQuickLookAssetFormat(img)).toBe('image');
    expect(classifyQuickLookAssetFormat(localVid)).toBe('localVideo');

    const { unmount } = render(<GeneralSettingsPane />);

    expect(screen.getByTestId('settings-quicklook-preview-modes')).toBeInTheDocument();
    const videoRow = screen.getByTestId('settings-preview-format-row-videoBookmark');

    // Default: every format inherits global (`fillLeft`)
    expect(
      resolveQuickLookPreviewMode(bili, useCoordinatorStore.getState().quickLookPreviewPrefs),
    ).toBe('fillLeft');

    // Override `videoBookmark` to Cinema Mode while keeping Global = Fill-Left
    fireEvent.click(within(videoRow).getByRole('radio', { name: '影院模式' }));

    const prefsAfter = useCoordinatorStore.getState().quickLookPreviewPrefs;
    expect(prefsAfter.globalMode).toBe('fillLeft');
    expect(prefsAfter.formatModes.videoBookmark).toBe('cinema');
    expect(prefsAfter.formatModes.image).toBe('global');
    expect(resolveQuickLookPreviewMode(bili, prefsAfter)).toBe('cinema');
    expect(resolveQuickLookPreviewMode(img, prefsAfter)).toBe('fillLeft');

    unmount();

    // Opening Quick Look on the Bilibili video automatically enters Cinema Mode
    mock.seedAssets([bili, img]);
    useLibraryStore.setState({ assets: [bili, img], allAssets: [bili, img] });
    useCoordinatorStore.setState({ quickLookAssetId: bili.id, inspectorOpen: true });

    render(<QuickLookOverlay />);
    expect(screen.getByTestId('quicklook-overlay').getAttribute('data-preview-mode')).toBe('cinema');
    expect(screen.getByTestId('quicklook-inspector-slot').style.width).toBe('0px');

    // Stepping to the Image asset (inherits global `fillLeft`) restores the right Inspector
    fireEvent.click(screen.getByRole('button', { name: '下一项素材' }));
    await waitFor(() => {
      expect(screen.getByTestId('quicklook-overlay').getAttribute('data-preview-mode')).toBe(
        'fillLeft',
      );
    });
    expect(screen.getByTestId('quicklook-inspector-slot').style.width).toBe('300px');
  });

  it('defaults video downloads to temporary cache and allows releasing local video space from Quick Look while keeping clip annotations', async () => {
    const clip: VideoClipAnnotation = {
      id: 'CLIP-KEEP-0001',
      startSeconds: 10,
      endSeconds: 22,
      title: '镜头转场',
      note: '保留这条片段笔记',
      colorHex: '#2A60E0',
      hasThumbnail: false,
      createdAt: 790_000_000,
      updatedAt: 790_000_000,
    };
    const bili = makeBiliVideoAsset({
      richMetadata: {
        socialPost: makeBiliVideoAsset().richMetadata!.socialPost!,
        videoClipAnnotations: [clip],
      },
    });
    mock.seedAssets([bili]);
    useLibraryStore.setState({ assets: [bili], allAssets: [bili] });
    useCoordinatorStore.setState({ quickLookAssetId: bili.id, inspectorOpen: true });

    render(<QuickLookOverlay />);

    // Local downloaded video badge shows temporary cache status & release button
    expect(screen.getByTestId('video-bookmark-local-badge')).toHaveTextContent('临时缓存');
    const releaseBtn = screen.getByTestId('video-bookmark-release-local');
    fireEvent.click(releaseBtn);

    // Switches seamlessly back to zero-download streaming player while retaining clip annotation
    await waitFor(() => {
      expect(screen.getByTestId('quicklook-streaming-video-player')).toBeInTheDocument();
    });
    const clipPanel = screen.getByTestId('video-clip-annotation-panel');
    expect(within(clipPanel).getByText('镜头转场')).toBeInTheDocument();
    expect(within(clipPanel).getByText('保留这条片段笔记')).toBeInTheDocument();
    const updated = await mock.fetchAssets(createDefaultFilterCriteria());
    expect(updated[0].fileName.endsWith('.md')).toBe(true);
  });

  it('lets users choose temporary cache (default) vs pinned offline inside VideoDownloadModal', async () => {
    const streamingBili = makeBiliVideoAsset({
      id: 'BILI-STREAM-0002',
      fileName: 'stream.md',
      mimeType: 'text/markdown',
      fileSizeBytes: 128,
    });
    mock.seedAssets([streamingBili]);
    useLibraryStore.setState({ assets: [streamingBili], allAssets: [streamingBili] });

    const onClose = vi.fn();
    render(
      <VideoDownloadModal
        open
        asset={streamingBili}
        attachment={streamingBili.richMetadata!.socialPost!.attachments[0]}
        attachmentIndex={0}
        mode="social"
        onClose={onClose}
      />,
    );

    const confirmBtn = await screen.findByTestId('video-download-confirm-btn');
    await waitFor(() => {
      expect(confirmBtn).not.toBeDisabled();
    });

    // Default storage policy is temporaryCache (`pinOffline: false`)
    fireEvent.click(confirmBtn);
    await waitFor(() => {
      expect(mock.mockExtractedAttachments.length).toBe(1);
    });
    expect(mock.mockExtractedAttachments[0].videoPreference?.pinOffline).toBe(false);
    const updated = await mock.fetchAssets(createDefaultFilterCriteria());
    expect(updated[0].pinnedOffline).toBe(false);
  });

  it('displays downloaded video cache breakdown in Settings and supports one-click release and batch release', async () => {
    const tempVideo = makeBiliVideoAsset({
      id: 'BILI-TEMP-1',
      title: '临时缓存视频 A',
      fileSizeBytes: 25 * 1024 * 1024,
      pinnedOffline: false,
    });
    const pinnedVideo = makeBiliVideoAsset({
      id: 'BILI-PIN-2',
      title: '常驻离线视频 B',
      fileSizeBytes: 40 * 1024 * 1024,
      pinnedOffline: true,
    });
    mock.seedAssets([tempVideo, pinnedVideo]);
    useLibraryStore.setState({
      assets: [tempVideo, pinnedVideo],
      allAssets: [tempVideo, pinnedVideo],
    });

    const { unmount } = render(<LibrarySettingsPane />);

    await waitFor(() => {
      expect(screen.getByTestId('settings-video-cache-list')).toBeInTheDocument();
    });
    expect(screen.getByText('临时缓存视频 A')).toBeInTheDocument();
    expect(screen.getByText('常驻离线视频 B')).toBeInTheDocument();

    // One-click release temporary videos skips pinned ones
    fireEvent.click(screen.getByTestId('settings-release-temp-video-cache-btn'));
    await waitFor(() => {
      expect(screen.queryByText('临时缓存视频 A')).not.toBeInTheDocument();
    });
    expect(screen.getByText('常驻离线视频 B')).toBeInTheDocument();

    unmount();

    // BatchActionPill exposes batch video release for multi-selected downloaded video bookmarks
    const tempVideo2 = makeBiliVideoAsset({
      id: 'BILI-TEMP-3',
      title: '临时缓存视频 C',
      fileSizeBytes: 15 * 1024 * 1024,
      pinnedOffline: false,
    });
    mock.seedAssets([pinnedVideo, tempVideo2]);
    useLibraryStore.setState({
      assets: [pinnedVideo, tempVideo2],
      allAssets: [pinnedVideo, tempVideo2],
    });
    useCoordinatorStore.setState({
      selectedAssetIds: [pinnedVideo.id, tempVideo2.id],
      quickLookAssetId: null,
    });

    render(<BatchActionPill />);
    const batchReleaseBtn = screen.getByTestId('batch-release-local-videos');
    expect(batchReleaseBtn).toHaveTextContent('释放视频空间 (2)');
    fireEvent.click(batchReleaseBtn);

    await waitFor(async () => {
      const updated = await mock.fetchAssets(createDefaultFilterCriteria());
      expect(updated.every((a) => a.fileName.endsWith('.md'))).toBe(true);
    });
  });

  it('never crashes Quick Look ErrorBoundary when downloading, releasing, or deleting a Bilibili video with zero clip annotations', async () => {
    const streamingBili = makeBiliVideoAsset({
      id: 'BILI-NOCLIP-DOWNLOAD-1',
      fileName: 'stream-only.md',
      mimeType: 'text/markdown',
      fileSizeBytes: 128,
      richMetadata: {
        socialPost: makeBiliVideoAsset().richMetadata!.socialPost!,
        videoClipAnnotations: [],
      },
    });
    const secondStreamingBili = makeBiliVideoAsset({
      id: 'BILI-NOCLIP-STREAM-2',
      title: '第二条 B 站在线视频',
      fileName: 'stream-only-2.md',
      mimeType: 'text/markdown',
      fileSizeBytes: 128,
      richMetadata: {
        socialPost: {
          ...makeBiliVideoAsset().richMetadata!.socialPost!,
          articleTitle: '第二条 B 站在线视频',
          originalURL: 'https://www.bilibili.com/video/BV1xx411c7mD',
          videoID: 'BV1xx411c7mD',
        },
        videoClipAnnotations: [],
      },
    });
    mock.seedAssets([streamingBili, secondStreamingBili]);
    useLibraryStore.setState({
      assets: [streamingBili, secondStreamingBili],
      allAssets: [streamingBili, secondStreamingBili],
    });
    useCoordinatorStore.setState({ quickLookAssetId: streamingBili.id, inspectorOpen: true });

    render(
      <ErrorBoundary fullScreen={false} overlay title="快速预览遇到意外中断">
        <QuickLookOverlay />
      </ErrorBoundary>,
    );

    // 1. Streaming embed opens with autoplay disabled by default
    const iframe = await screen.findByTestId('streaming-embed-iframe');
    expect(iframe.getAttribute('src')).toContain('autoplay=0');
    expect(iframe.getAttribute('src')).not.toContain('autoplay=1');
    expect(iframe.getAttribute('allow') ?? '').not.toContain('autoplay');
    expect(screen.queryByText('快速预览遇到意外中断')).toBeNull();

    // 2. Download video in-place (canCaptureClips transitions false -> true with 0 clips): must not crash
    fireEvent.click(screen.getByTestId('video-bookmark-save-asset'));
    const confirmBtn = await screen.findByTestId('video-download-confirm-btn');
    await waitFor(() => {
      expect(confirmBtn).not.toBeDisabled();
    });
    fireEvent.click(confirmBtn);

    const boundVideo = (await screen.findByTestId('bound-local-video-player')) as HTMLVideoElement;
    expect(boundVideo.hasAttribute('autoplay')).toBe(false);
    expect(screen.getByTestId('video-clip-annotation-panel')).toBeInTheDocument();
    expect(screen.queryByText('快速预览遇到意外中断')).toBeNull();

    // 3. Release local video space (canCaptureClips transitions true -> false with 0 clips): must not crash
    fireEvent.click(screen.getByTestId('video-bookmark-release-local'));
    await waitFor(() => {
      expect(screen.getByTestId('quicklook-streaming-video-player')).toBeInTheDocument();
    });
    expect(screen.queryByTestId('video-clip-annotation-panel')).toBeNull();
    expect(screen.queryByText('快速预览遇到意外中断')).toBeNull();

    // 4. Re-download video 1, then delete video 1 so Quick Look steps to streaming-only video 2: must not crash
    fireEvent.click(screen.getByTestId('video-bookmark-save-asset'));
    const confirmAgain = await screen.findByTestId('video-download-confirm-btn');
    await waitFor(() => {
      expect(confirmAgain).not.toBeDisabled();
    });
    fireEvent.click(confirmAgain);
    await screen.findByTestId('bound-local-video-player');

    fireEvent.click(screen.getAllByRole('button', { name: '移至回收站' })[0]);
    await waitFor(() => {
      expect(useCoordinatorStore.getState().quickLookAssetId).toBe(secondStreamingBili.id);
    });
    expect(screen.getByTestId('quicklook-streaming-video-player')).toBeInTheDocument();
    expect(screen.queryByText('快速预览遇到意外中断')).toBeNull();

    // 5. Deleting the final video closes Quick Look cleanly without crashing
    fireEvent.click(screen.getAllByRole('button', { name: '移至回收站' })[0]);
    await waitFor(() => {
      expect(useCoordinatorStore.getState().quickLookAssetId).toBeNull();
    });
    expect(screen.queryByText('快速预览遇到意外中断')).toBeNull();
  });

  it('defaults opened videos to paused (no autoplay) across local and streaming views, with an optional Settings toggle', async () => {
    const localVid = makeLocalVideoAsset('LOCAL-NO-AUTOPLAY-1');
    mock.seedAssets([localVid]);
    useLibraryStore.setState({ assets: [localVid], allAssets: [localVid] });
    useCoordinatorStore.setState({ quickLookAssetId: localVid.id, inspectorOpen: true });

    const { unmount } = render(<QuickLookOverlay />);

    const videoEl = screen.getByTestId('quicklook-local-video') as HTMLVideoElement;
    expect(videoEl.hasAttribute('autoplay')).toBe(false);
    expect(useCoordinatorStore.getState().quickLookPreviewPrefs.autoPlayVideo).toBe(false);
    unmount();

    render(<GeneralSettingsPane />);
    const row = screen.getByTestId('settings-quicklook-autoplay-video-row');
    const toggle = within(row).getByRole('switch', { name: '打开视频时自动播放' });
    expect(toggle).toHaveAttribute('aria-checked', 'false');

    fireEvent.click(toggle);
    expect(useCoordinatorStore.getState().quickLookPreviewPrefs.autoPlayVideo).toBe(true);
    expect(toggle).toHaveAttribute('aria-checked', 'true');

    // Resetting Quick Look defaults turns autoPlayVideo back off
    fireEvent.click(screen.getByTestId('settings-quicklook-modes-reset'));
    expect(useCoordinatorStore.getState().quickLookPreviewPrefs.autoPlayVideo).toBe(false);
  });
});
