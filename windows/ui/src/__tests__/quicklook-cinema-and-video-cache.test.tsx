import { describe, it, expect, beforeEach, vi } from 'vitest';
import { render, screen, fireEvent, waitFor, within } from '@testing-library/react';
import { InMemoryMockTransport, TauriIpcError, normalizeIpcError, setTransport } from '../api/transport';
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

  it('expands the left video detail panel, removes duplicate edge hide bar & bottom HUD clutter, and toggles Cinema Mode via top-bar button', async () => {
    const bili = makeBiliVideoAsset();
    mock.seedAssets([bili]);
    useLibraryStore.setState({ assets: [bili], allAssets: [bili] });
    useCoordinatorStore.setState({ quickLookAssetId: bili.id, inspectorOpen: true });

    render(<QuickLookOverlay />);

    const overlay = screen.getByTestId('quicklook-overlay');
    const viewer = screen.getByTestId('quicklook-social-viewer');
    const toggleBtn = screen.getByTestId('quicklook-toggle-inspector-btn');

    expect(overlay.getAttribute('data-preview-mode')).toBe('fillLeft');
    expect(viewer.className).toContain('max-w-[1440px]');
    expect(viewer.className).not.toContain('max-w-[760px]');
    expect(screen.queryByTestId('quicklook-sidebar-hide-bar')).toBeNull();
    expect(screen.getByTestId('quicklook-inspector-slot').style.width).toBe('300px');
    // When Inspector is open on a video bookmark, bottom HUD is completely omitted (zero duplicate stars/actions)
    expect(screen.queryByTestId('quicklook-bottom-hud')).toBeNull();
    // Empty clip annotation panel defaults to compact single-row folded bar without timeline
    expect(screen.getByTestId('video-clip-annotation-panel')).toHaveAttribute(
      'data-collapsed-empty',
      'true',
    );
    expect(screen.queryByTestId('video-clip-timeline')).toBeNull();

    // Click the top-right Inspector toggle -> collapses right sidebar and enters Cinema Mode with compact HUD
    fireEvent.click(toggleBtn);

    await waitFor(() => {
      expect(screen.getByTestId('quicklook-overlay').getAttribute('data-preview-mode')).toBe(
        'cinema',
      );
    });
    expect(screen.getByTestId('quicklook-cinema-badge')).toHaveTextContent('影院模式');
    expect(screen.getByTestId('quicklook-social-viewer').className).toContain('max-w-none');
    expect(screen.getByTestId('quicklook-inspector-slot').style.width).toBe('0px');
    expect(screen.getByTestId('quicklook-bottom-hud')).toBeInTheDocument();
    expect(screen.getByTestId('quicklook-cinema-more-btn')).toBeInTheDocument();

    // Clicking the toggle button again restores Fill-Left mode and expands the right sidebar
    fireEvent.click(screen.getByTestId('quicklook-toggle-inspector-btn'));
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

    // Local downloaded video status pill shows clean "本地缓存" status & opens menu with release action
    const statusBadge = screen.getByTestId('video-bookmark-local-badge');
    expect(statusBadge).toHaveTextContent('本地缓存');
    fireEvent.click(statusBadge);
    const releaseBtn = await screen.findByTestId('video-bookmark-release-local');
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

    // 3. Release local video space via unified status dropdown (canCaptureClips transitions true -> false with 0 clips): must not crash
    fireEvent.click(screen.getByTestId('video-bookmark-local-badge'));
    fireEvent.click(await screen.findByTestId('video-bookmark-release-local'));
    await waitFor(() => {
      expect(screen.getByTestId('quicklook-streaming-video-player')).toBeInTheDocument();
    });
    expect(screen.queryByTestId('video-clip-annotation-panel')).toBeNull();
    expect(screen.queryByText('快速预览遇到意外中断')).toBeNull();

    // 4. Re-download video 1, then move video 1 to trash via Inspector "···" menu so Quick Look steps to streaming-only video 2: must not crash
    fireEvent.click(screen.getByTestId('video-bookmark-save-asset'));
    const confirmAgain = await screen.findByTestId('video-download-confirm-btn');
    await waitFor(() => {
      expect(confirmAgain).not.toBeDisabled();
    });
    fireEvent.click(confirmAgain);
    await screen.findByTestId('bound-local-video-player');

    fireEvent.click(screen.getByTestId('inspector-quick-actions-more-btn'));
    fireEvent.click(await screen.findByTestId('inspector-move-to-trash-item'));
    await waitFor(() => {
      expect(useCoordinatorStore.getState().quickLookAssetId).toBe(secondStreamingBili.id);
    });
    expect(screen.getByTestId('quicklook-streaming-video-player')).toBeInTheDocument();
    expect(screen.queryByText('快速预览遇到意外中断')).toBeNull();

    // 5. Deleting the final video closes Quick Look cleanly without crashing
    fireEvent.click(screen.getByTestId('inspector-quick-actions-more-btn'));
    fireEvent.click(await screen.findByTestId('inspector-move-to-trash-item'));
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

  it('preserves <video src> when stepping directly between two downloaded video bookmarks', async () => {
    const biliA = makeBiliVideoAsset({ id: 'BILI-STEP-A', title: '视频 A' });
    const biliB = makeBiliVideoAsset({ id: 'BILI-STEP-B', title: '视频 B' });
    vi.spyOn(mock, 'originalUrl').mockImplementation(
      (id) => `http://charkle-media.localhost/original/${id}`,
    );
    mock.seedAssets([biliA, biliB]);
    useLibraryStore.setState({ assets: [biliA, biliB], allAssets: [biliA, biliB] });
    useCoordinatorStore.setState({ quickLookAssetId: biliA.id, inspectorOpen: true });

    render(<QuickLookOverlay />);

    const videoA = screen.getByTestId('bound-local-video-player') as HTMLVideoElement;
    expect(videoA.getAttribute('src')).toContain('/original/BILI-STEP-A');

    // Step directly to downloaded Video B: the newly mounted <video> must retain its src attribute!
    fireEvent.click(screen.getByRole('button', { name: '下一项素材' }));
    await waitFor(() => {
      expect(useCoordinatorStore.getState().quickLookAssetId).toBe(biliB.id);
    });
    const videoB = screen.getByTestId('bound-local-video-player') as HTMLVideoElement;
    expect(videoB.getAttribute('src')).toContain('/original/BILI-STEP-B');
  });

  it('resets per-session Cinema sidebar override when Quick Look closes and reopens, and sets aria-modal on ModalShell', async () => {
    const bili = makeBiliVideoAsset({ id: 'BILI-OVERRIDE-RESET' });
    mock.seedAssets([bili]);
    useLibraryStore.setState({ assets: [bili], allAssets: [bili] });
    useCoordinatorStore.getState().setQuickLookFormatMode('videoBookmark', 'cinema');
    useCoordinatorStore.setState({ quickLookAssetId: bili.id, inspectorOpen: true });

    render(<QuickLookOverlay />);
    expect(screen.getByTestId('quicklook-overlay').getAttribute('data-preview-mode')).toBe('cinema');

    // Temporarily reveal Inspector during this Quick Look session
    fireEvent.click(screen.getByTestId('quicklook-toggle-inspector-btn'));
    await waitFor(() => {
      expect(screen.getByTestId('quicklook-overlay').getAttribute('data-preview-mode')).toBe(
        'fillLeft',
      );
    });

    // Close and reopen Quick Look -> must honor Cinema Mode preference again (no stale override)
    useCoordinatorStore.getState().closeQuickLook();
    await waitFor(() => {
      expect(screen.queryByTestId('quicklook-overlay')).toBeNull();
    });
    useCoordinatorStore.getState().openQuickLook(bili.id, null);
    await waitFor(() => {
      expect(screen.getByTestId('quicklook-overlay').getAttribute('data-preview-mode')).toBe(
        'cinema',
      );
    });

    // Open VideoDownloadModal via unified status dropdown and verify ModalShell sets aria-modal="true" so global Spacebar won't leak
    fireEvent.click(screen.getByTestId('video-bookmark-local-badge'));
    fireEvent.click(await screen.findByTestId('video-bookmark-redownload-quality'));
    const modal = await screen.findByTestId('video-download-modal');
    const dialogPopup = modal.closest('[role="dialog"]');
    expect(dialogPopup).not.toBeNull();
    expect(dialogPopup?.getAttribute('aria-modal')).toBe('true');
  });

  it('normalizes structured Rust IpcError objects into TauriIpcError instances and avoids detaching standalone videos during cache release', async () => {
    const ipcErr = normalizeIpcError({ code: 'invalid_operation', message: '下载需要 FFmpeg' });
    expect(ipcErr).toBeInstanceOf(Error);
    expect(ipcErr).toBeInstanceOf(TauriIpcError);
    expect(ipcErr.message).toBe('下载需要 FFmpeg');
    expect((ipcErr as TauriIpcError).code).toBe('invalid_operation');

    // Mount a standalone local video element alongside a temp bookmark video; releasing all temp
    // bookmark video cache must NOT strip the standalone local video element's src.
    const tempBookmark = makeBiliVideoAsset({ id: 'BILI-TEMP-DETACH', pinnedOffline: false });
    const standalone = makeLocalVideoAsset('LOCAL-SAFE-KEEP');
    vi.spyOn(mock, 'originalUrl').mockImplementation(
      (id) => `http://charkle-media.localhost/original/${id}`,
    );
    mock.seedAssets([tempBookmark, standalone]);
    useLibraryStore.setState({
      assets: [tempBookmark, standalone],
      allAssets: [tempBookmark, standalone],
    });
    useCoordinatorStore.setState({ quickLookAssetId: standalone.id, inspectorOpen: true });

    render(<QuickLookOverlay />);
    const localVideoEl = screen.getByTestId('quicklook-local-video') as HTMLVideoElement;
    expect(localVideoEl.getAttribute('src')).toContain('/original/LOCAL-SAFE-KEEP');

    await useLibraryStore.getState().releaseAllDownloadedVideoCache(false);
    expect(localVideoEl.getAttribute('src')).toContain('/original/LOCAL-SAFE-KEEP');
  });

  it('preserves a full-width 40px draggable Windows titlebar with native caption controls and a distinct back button in Quick Look', async () => {
    const bili = makeBiliVideoAsset({ id: 'BILI-TITLEBAR-1' });
    mock.seedAssets([bili]);
    useLibraryStore.setState({ assets: [bili], allAssets: [bili] });
    useCoordinatorStore.setState({
      quickLookAssetId: bili.id,
      inspectorOpen: true,
      windowMaximized: false,
    });

    const minSpy = vi.spyOn(mock, 'windowMinimize');
    const maxSpy = vi.spyOn(mock, 'windowToggleMaximize');
    const closeWinSpy = vi.spyOn(mock, 'windowClose');

    render(<QuickLookOverlay />);

    const overlay = screen.getByTestId('quicklook-overlay');
    const titlebar = screen.getByTestId('quicklook-titlebar');
    const backBtn = screen.getByTestId('quicklook-close-btn');
    const inspectorToggle = screen.getByTestId('quicklook-toggle-inspector-btn');
    const minBtn = screen.getByTestId('quicklook-window-minimize-btn');
    const maxBtn = screen.getByTestId('quicklook-window-maximize-btn');
    const closeWinBtn = screen.getByTestId('quicklook-window-close-window-btn');

    // Vertical stack layout: 40px full-width Windows titlebar sits above the stage + inspector split
    expect(overlay.className).toContain('flex-col');
    expect(titlebar.className).toContain('h-[40px]');
    expect(titlebar.hasAttribute('data-tauri-drag-region')).toBe(true);
    expect(titlebar.getAttribute('data-tauri-drag-region')).not.toBe('false');

    // Asset title inside the titlebar is also marked draggable so users can drag the window from it
    const titleHeading = within(titlebar).getByRole('heading', { level: 2 });
    expect(titleHeading).toHaveTextContent(bili.title);
    expect(titleHeading.hasAttribute('data-tauri-drag-region')).toBe(true);

    // Every interactive control opts out of window dragging
    for (const btn of [backBtn, inspectorToggle, minBtn, maxBtn, closeWinBtn]) {
      expect(btn.getAttribute('data-tauri-drag-region')).toBe('false');
    }

    // Clicking titlebar empty area does NOT close Quick Look
    fireEvent.click(titlebar);
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(bili.id);

    // Double-clicking a button inside titlebar does NOT maximize; double-clicking the bar itself DOES
    fireEvent.doubleClick(inspectorToggle);
    expect(maxSpy).not.toHaveBeenCalled();

    fireEvent.doubleClick(titlebar);
    await waitFor(() => {
      expect(maxSpy).toHaveBeenCalledTimes(1);
      expect(useCoordinatorStore.getState().windowMaximized).toBe(true);
    });

    // Native Win11 caption controls work directly from Quick Look
    fireEvent.click(minBtn);
    expect(minSpy).toHaveBeenCalledTimes(1);

    fireEvent.click(maxBtn);
    await waitFor(() => {
      expect(maxSpy).toHaveBeenCalledTimes(2);
      expect(useCoordinatorStore.getState().windowMaximized).toBe(false);
    });

    fireEvent.click(closeWinBtn);
    expect(closeWinSpy).toHaveBeenCalledTimes(1);

    // Clicking top-left Back button closes Quick Look without closing the app window
    expect(backBtn).toHaveAttribute('aria-label', '关闭快速预览');
    fireEvent.click(backBtn);
    await waitFor(() => {
      expect(useCoordinatorStore.getState().quickLookAssetId).toBeNull();
    });
    expect(closeWinSpy).toHaveBeenCalledTimes(1);
  });
});
