import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { render, screen, fireEvent, waitFor, act } from '@testing-library/react';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { WindowResizeEdges } from '../features/chrome/WindowResizeEdges';
import { QuickLookOverlay } from '../features/quicklook/QuickLookOverlay';
import { classifyVideoError } from '../features/quicklook/videoPlaybackRecovery';
import { useCoordinatorStore, useLibraryStore, useMoodboardStore, useSyncAIStore } from '../stores';
import {
  createDefaultFilterCriteria,
  createDefaultQuickLookPreviewPreferences,
  type AssetRecord,
} from '../types/domain';

function makeBoundCloudVideoBookmark(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? 'CLOUD-BILI-0001',
    contentHash: overrides.contentHash ?? 'sha256-cloud-bili-stable-1',
    folderID: null,
    mediaKind: 'webBookmark',
    mimeType: 'video/mp4',
    title: '云端同步视频书签',
    fileName: 'cloud-bili.mp4',
    notes: '测试备注',
    tags: ['参考'],
    suggestedTags: [],
    rating: 4,
    pixelWidth: 1920,
    pixelHeight: 1080,
    fileSizeBytes: 24_000_000,
    durationSeconds: 120,
    dominantColors: [{ hex: '#2A60E0', l: 48, a: 12, b: -54, proportion: 0.6 }],
    waveformPeaks: [],
    sourceURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    sourceDomain: 'www.bilibili.com',
    ocrText: null,
    aiDescription: null,
    richMetadata: {
      socialPost: {
        platform: 'bilibili',
        authorName: '演示作者',
        authorHandle: 'UP 1001',
        publishedAtText: '2026-11-20',
        bodyText: '',
        articleTitle: '云端同步视频书签',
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
        videoDurationSeconds: 120,
        videoID: 'BV1GJ411x7h7',
        videoCID: 654321,
      },
      videoClipAnnotations: [],
    },
    driveFileID: 'drive-file-cloud-1',
    isLocalOriginalCached: true,
    pinnedOffline: false,
    isTrashed: false,
    createdAt: 790_000_000,
    updatedAt: 790_000_000,
    updatedHLC: 1,
    ...overrides,
  };
}

function makeStandaloneCloudVideo(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? 'CLOUD-VIDEO-0001',
    contentHash: overrides.contentHash ?? 'sha256-standalone-video-1',
    folderID: null,
    mediaKind: 'video',
    mimeType: 'video/mp4',
    title: '云端下载素材.mp4',
    fileName: 'cloud-clip.mp4',
    notes: '',
    tags: [],
    suggestedTags: [],
    rating: 0,
    pixelWidth: 1920,
    pixelHeight: 1080,
    fileSizeBytes: 18_500_000,
    durationSeconds: 45,
    dominantColors: [{ hex: '#1B1C20', l: 12, a: 0, b: -2, proportion: 0.7 }],
    waveformPeaks: [],
    sourceURL: null,
    sourceDomain: null,
    ocrText: null,
    aiDescription: null,
    richMetadata: null,
    driveFileID: 'drive-file-standalone-1',
    isLocalOriginalCached: false,
    pinnedOffline: false,
    isTrashed: false,
    createdAt: 790_000_000,
    updatedAt: 790_000_000,
    updatedHLC: 1,
    ...overrides,
  };
}

function setMockFullscreenElement(el: Element | null) {
  Object.defineProperty(document, 'fullscreenElement', {
    configurable: true,
    value: el,
  });
}

describe('Cloud video playback stability & Windows fullscreen edge-gap regressions', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    window.localStorage.clear();
    setMockFullscreenElement(null);
    delete document.documentElement.dataset.fullscreen;
    mock = new InMemoryMockTransport(false);
    vi.spyOn(mock, 'originalUrl').mockImplementation(
      (id) => `http://charkle-media.localhost/original/${id}`,
    );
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
      windowMaximized: false,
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
      mediaRevision: 0,
      thumbnailRevisions: {},
      videoRevisions: {},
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

  afterEach(() => {
    setMockFullscreenElement(null);
    delete document.documentElement.dataset.fullscreen;
    vi.useRealTimers();
  });

  it('does NOT remount or change src of an active bound cloud video when background sync bumps global mediaRevision or updates asset metadata', () => {
    const bookmark = makeBoundCloudVideoBookmark({ contentHash: '' });
    mock.seedAssets([bookmark]);
    useLibraryStore.setState({ assets: [bookmark], allAssets: [bookmark] });
    useCoordinatorStore.setState({ quickLookAssetId: bookmark.id, inspectorOpen: true });

    render(<QuickLookOverlay />);

    const videoBefore = screen.getByTestId('bound-local-video-player') as HTMLVideoElement;
    const srcBefore = videoBefore.getAttribute('src');
    expect(srcBefore).toContain(`/original/${bookmark.id}`);

    // Simulate background sync completing (`bumpMediaRevision`) + metadata touch (`updatedAt`)
    act(() => {
      useLibraryStore.getState().bumpMediaRevision();
      useLibraryStore.getState().bumpMediaRevision();
      const updated = {
        ...bookmark,
        updatedAt: Number(bookmark.updatedAt) + 5000,
        tags: ['参考', '新标签'],
      };
      useLibraryStore.setState({ assets: [updated], allAssets: [updated] });
    });

    const videoAfter = screen.getByTestId('bound-local-video-player') as HTMLVideoElement;
    expect(videoAfter).toBe(videoBefore);
    expect(videoAfter.getAttribute('src')).toBe(srcBefore);

    // Explicit per-asset video revision bump (e.g. re-downloaded video replacement) DOES refresh src
    act(() => {
      useLibraryStore.getState().bumpVideoRevisions([bookmark.id]);
    });
    const videoRefreshed = screen.getByTestId('bound-local-video-player') as HTMLVideoElement;
    expect(videoRefreshed.getAttribute('src')).not.toBe(srcBefore);
  });

  it('ignores MEDIA_ERR_ABORTED and recovers in-place from transient MEDIA_ERR_NETWORK without unmounting video, while showing retry button after exhausted failures', async () => {
    vi.useFakeTimers();

    expect(classifyVideoError({ error: { code: 1 } } as unknown as HTMLVideoElement)).toBe('ignore');
    expect(classifyVideoError({ error: { code: 2 } } as unknown as HTMLVideoElement)).toBe('retryable');
    expect(classifyVideoError({ error: { code: 3 } } as unknown as HTMLVideoElement)).toBe('fatal');
    expect(classifyVideoError({ error: null } as unknown as HTMLVideoElement)).toBe('fatal');

    const cloudVideo = makeStandaloneCloudVideo();
    mock.seedAssets([cloudVideo]);
    useLibraryStore.setState({ assets: [cloudVideo], allAssets: [cloudVideo] });
    useCoordinatorStore.setState({ quickLookAssetId: cloudVideo.id, inspectorOpen: true });

    render(<QuickLookOverlay />);

    const videoEl = screen.getByTestId('quicklook-local-video') as HTMLVideoElement;
    const loadSpy = vi.spyOn(videoEl, 'load').mockImplementation(() => {});
    const playSpy = vi.spyOn(videoEl, 'play').mockImplementation(() => Promise.resolve());
    Object.defineProperty(videoEl, 'paused', { configurable: true, value: false });
    Object.defineProperty(videoEl, 'currentTime', {
      configurable: true,
      writable: true,
      value: 14.5,
    });

    // 1. MEDIA_ERR_ABORTED (code 1) MUST be ignored — player stays mounted, no reload
    Object.defineProperty(videoEl, 'error', { configurable: true, value: { code: 1 } });
    fireEvent.error(videoEl);
    expect(screen.getByTestId('quicklook-local-video')).toBe(videoEl);
    expect(loadSpy).not.toHaveBeenCalled();

    // 2. First transient MEDIA_ERR_NETWORK (code 2) retries in-place on the SAME `<video>` element
    Object.defineProperty(videoEl, 'error', { configurable: true, value: { code: 2 } });
    fireEvent.error(videoEl);
    expect(screen.getByTestId('quicklook-local-video')).toBe(videoEl);

    act(() => {
      vi.advanceTimersByTime(400);
    });
    expect(loadSpy).toHaveBeenCalledTimes(1);
    expect(screen.getByTestId('quicklook-local-video')).toBe(videoEl);

    // When metadata returns, playback seeks back to the previous timestamp and resumes
    fireEvent(videoEl, new Event('loadedmetadata'));
    expect(videoEl.currentTime).toBe(14.5);
    expect(playSpy).toHaveBeenCalledTimes(1);

    // Playing cleanly resets the retry budget
    fireEvent(videoEl, new Event('playing'));

    // 3. Exhausting retries surfaces the fallback card with a working manual retry button
    fireEvent.error(videoEl);
    act(() => {
      vi.advanceTimersByTime(400);
    });
    fireEvent.error(videoEl);
    act(() => {
      vi.advanceTimersByTime(900);
    });
    fireEvent.error(videoEl);

    const retryBtn = screen.getByTestId('quicklook-video-retry-btn');
    expect(retryBtn).toBeInTheDocument();

    fireEvent.click(retryBtn);
    const reloadedVideo = screen.getByTestId('quicklook-local-video') as HTMLVideoElement;
    expect(reloadedVideo.getAttribute('src')).toContain('retry-1');
  });

  it('prevents accidental Quick Look dismissal when dragging off the video stage or pressing Escape/Space in fullscreen', () => {
    const cloudVideo = makeStandaloneCloudVideo({ id: 'CLOUD-FS-GUARD-1' });
    mock.seedAssets([cloudVideo]);
    useLibraryStore.setState({ assets: [cloudVideo], allAssets: [cloudVideo] });
    useCoordinatorStore.setState({ quickLookAssetId: cloudVideo.id, inspectorOpen: true });

    render(<QuickLookOverlay />);

    const videoEl = screen.getByTestId('quicklook-local-video');
    const scrim = document.querySelector('.win-smoke-scrim') as HTMLElement;
    expect(scrim).toBeTruthy();

    // Dragging starting on `<video>` (e.g. scrubber) and releasing on dark scrim MUST NOT close Quick Look
    fireEvent.mouseDown(videoEl);
    fireEvent.click(scrim);
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(cloudVideo.id);

    // Pressing Escape or Space while `document.fullscreenElement` is active MUST NOT close Quick Look
    setMockFullscreenElement(videoEl);
    fireEvent(document, new Event('fullscreenchange'));
    fireEvent.keyDown(window, { key: 'Escape', code: 'Escape' });
    fireEvent.keyDown(window, { key: ' ', code: 'Space' });
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(cloudVideo.id);

    // Immediately exiting fullscreen sets a short Escape grace window so Chromium's duplicate Escape
    // doesn't also close Quick Look
    setMockFullscreenElement(null);
    fireEvent(document, new Event('fullscreenchange'));
    fireEvent.keyDown(window, { key: 'Escape', code: 'Escape' });
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(cloudVideo.id);

    // Direct backdrop click (outside fullscreen and without starting inside media) still closes Quick Look
    fireEvent.mouseDown(scrim);
    fireEvent.click(scrim);
    expect(useCoordinatorStore.getState().quickLookAssetId).toBeNull();
  });

  it('hides WindowResizeEdges completely during HTML5 fullscreen and restores them on exit', async () => {
    useCoordinatorStore.setState({ windowMaximized: false });
    render(<WindowResizeEdges />);

    expect(screen.getByTestId('window-resize-West')).toBeInTheDocument();
    expect(screen.getByTestId('window-resize-North')).toBeInTheDocument();

    setMockFullscreenElement(document.body);
    fireEvent(document, new Event('fullscreenchange'));
    await waitFor(() => {
      expect(screen.queryByTestId('window-resize-West')).toBeNull();
      expect(screen.queryByTestId('window-resize-North')).toBeNull();
    });

    setMockFullscreenElement(null);
    fireEvent(document, new Event('fullscreenchange'));
    await waitFor(() => {
      expect(screen.getByTestId('window-resize-West')).toBeInTheDocument();
    });
  });
});
