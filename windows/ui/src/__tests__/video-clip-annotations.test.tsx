import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { InspectorView } from '../features/inspector/InspectorView';
import { QuickLookOverlay } from '../features/quicklook/QuickLookOverlay';
import { SocialPostViewer } from '../features/quicklook/SocialPostViewer';
import { useCoordinatorStore, useLibraryStore } from '../stores';
import {
  formatVideoClipRange,
  parseVideoTimestamp,
  type AssetRecord,
} from '../types/domain';

function makeBilibiliBoundVideoAsset(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? '30000000-0000-4000-8000-000000000001',
    contentHash: 'hash-bili-clip-1',
    folderID: null,
    mediaKind: 'webBookmark',
    mimeType: 'video/mp4',
    title: '电影感运镜与布光实战',
    fileName: '电影感运镜与布光实战.mp4',
    notes: '',
    tags: ['Bilibili'],
    suggestedTags: [],
    rating: 0,
    pixelWidth: 1920,
    pixelHeight: 1080,
    durationSeconds: 180,
    fileSizeBytes: 24 * 1024 * 1024,
    dominantColors: [{ hex: '#2A60E0', l: 46, a: 20, b: -54, proportion: 0.7 }],
    waveformPeaks: [],
    sourceURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
    sourceDomain: 'www.bilibili.com',
    richMetadata: {
      socialPost: {
        platform: 'bilibili',
        authorName: '影视工坊',
        authorHandle: 'UP 8848',
        bodyText: '完整布光与运镜分解。',
        articleTitle: '电影感运镜与布光实战',
        mediaURLs: ['https://i0.hdslb.com/bfs/archive/bili-cover.jpg'],
        mediaThumbnailURLs: ['https://i0.hdslb.com/bfs/archive/bili-cover.jpg'],
        attachments: [
          {
            id: 'bili-video-0',
            kind: 'video',
            url: 'https://www.bilibili.com/video/BV1GJ411x7h7',
            thumbnailURL: 'https://i0.hdslb.com/bfs/archive/bili-cover.jpg',
          },
        ],
        hasVideo: true,
        originalURL: 'https://www.bilibili.com/video/BV1GJ411x7h7',
        videoDurationSeconds: 180,
        videoSummary: '逆光轮廓光与轨道推镜。',
        videoOutline: ['00:00 开场', '00:45 实战演示'],
        videoID: 'BV1GJ411x7h7',
        videoCID: 778899,
      },
    },
    pinnedOffline: false,
    isLocalOriginalCached: true,
    isTrashed: false,
    createdAt: 1000,
    updatedAt: 1000,
    updatedHLC: 1,
    ...overrides,
  };
}

function stubCanvasFrameCapture() {
  const drawImage = vi.fn();
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({
    drawImage,
  } as never);
  vi.spyOn(HTMLCanvasElement.prototype, 'toDataURL').mockReturnValue(
    'data:image/jpeg;base64,/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA==',
  );
  return { drawImage };
}

function configureVideoMetrics(
  video: HTMLVideoElement,
  opts: { currentTime?: number; duration?: number; paused?: boolean } = {},
) {
  let time = opts.currentTime ?? 0;
  let paused = opts.paused ?? true;
  Object.defineProperty(video, 'videoWidth', { configurable: true, value: 1280 });
  Object.defineProperty(video, 'videoHeight', { configurable: true, value: 720 });
  Object.defineProperty(video, 'duration', { configurable: true, value: opts.duration ?? 180 });
  Object.defineProperty(video, 'currentTime', {
    configurable: true,
    get: () => time,
    set: (v: number) => {
      time = v;
    },
  });
  Object.defineProperty(video, 'paused', {
    configurable: true,
    get: () => paused,
  });
  const playSpy = vi.spyOn(video, 'play').mockImplementation(async () => {
    paused = false;
    fireEvent(video, new Event('play'));
  });
  const pauseSpy = vi.spyOn(video, 'pause').mockImplementation(() => {
    paused = true;
    fireEvent(video, new Event('pause'));
  });
  return {
    playSpy,
    pauseSpy,
    setTime(next: number) {
      time = next;
      fireEvent(video, new Event('timeupdate'));
    },
    getTime: () => time,
  };
}

function stubTimelineRect(timeline: HTMLElement, width = 360, left = 100) {
  vi.spyOn(timeline, 'getBoundingClientRect').mockReturnValue({
    x: left,
    y: 0,
    left,
    right: left + width,
    top: 0,
    bottom: 40,
    width,
    height: 40,
    toJSON: () => ({}),
  });
}

describe('Windows Video Clip Annotations (non-destructive time-range bookmarks in source detail page)', () => {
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
      pendingVideoClipSeek: null,
      inspectorOpen: true,
      toasts: [],
    });
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('parses and formats video clip timestamps cleanly', () => {
    expect(parseVideoTimestamp('12')).toBe(12);
    expect(parseVideoTimestamp('01:24')).toBe(84);
    expect(parseVideoTimestamp('1:02:05')).toBe(3725);
    expect(parseVideoTimestamp('00：18.5')).toBe(18.5);
    expect(parseVideoTimestamp('00:65')).toBeNull();
    expect(parseVideoTimestamp('abc')).toBeNull();
    expect(formatVideoClipRange(12, 25)).toBe('00:12 – 00:25');
    expect(formatVideoClipRange(12, 12)).toBe('00:12');
  });

  it('keeps mark-in/out & trim handles hidden until entering Marking Mode, then supports unified marking, persistence, seek/loop, edit, and delete', async () => {
    const { drawImage } = stubCanvasFrameCapture();
    const biliAsset = makeBilibiliBoundVideoAsset();
    mock.seedAssets([biliAsset]);
    useLibraryStore.setState({ assets: [biliAsset], allAssets: [biliAsset] });

    const Host: React.FC = () => {
      const liveAsset = useLibraryStore((s) => s.allAssets.find((a) => a.id === biliAsset.id))!;
      return <SocialPostViewer asset={liveAsset} />;
    };

    render(<Host />);

    const video = screen.getByTestId('bound-local-video-player') as HTMLVideoElement;
    const controls = configureVideoMetrics(video, { currentTime: 12, duration: 180 });
    fireEvent(video, new Event('loadedmetadata'));

    // Browse Mode: only "标记片段" is shown; Mark In / Mark Out and drag handles are hidden
    expect(screen.getByTestId('clip-new-btn')).toBeInTheDocument();
    expect(screen.queryByTestId('clip-mark-in-btn')).toBeNull();
    expect(screen.queryByTestId('clip-mark-out-btn')).toBeNull();
    expect(screen.queryByTestId('clip-handle-start')).toBeNull();
    expect(screen.queryByTestId('clip-handle-end')).toBeNull();
    expect(screen.queryByTestId('video-clip-editor')).toBeNull();

    // Enter Marking Mode -> unified marking controls, left/right trim handles, and guide appear
    fireEvent.click(screen.getByTestId('clip-new-btn'));
    expect(screen.getByTestId('video-clip-editor')).toBeInTheDocument();
    expect(screen.getByTestId('clip-mark-in-btn')).toBeInTheDocument();
    expect(screen.getByTestId('clip-mark-out-btn')).toBeInTheDocument();
    expect(screen.getByTestId('clip-handle-start')).toBeInTheDocument();
    expect(screen.getByTestId('clip-handle-end')).toBeInTheDocument();
    expect(screen.getByTestId('clip-trim-guide').textContent).toContain('拖动左右拉手');
    expect((screen.getByTestId('clip-start-input') as HTMLInputElement).value).toBe('00:12');
    expect(drawImage).toHaveBeenCalled();

    // Advance playhead to 00:25 and click Mark Out inside Marking Mode
    controls.setTime(25);
    fireEvent.click(screen.getByTestId('clip-mark-out-btn'));
    expect((screen.getByTestId('clip-end-input') as HTMLInputElement).value).toBe('00:25');

    // Fill title + annotation note and save
    fireEvent.change(screen.getByTestId('clip-title-input'), {
      target: { value: '推镜转场参考' },
    });
    fireEvent.change(screen.getByTestId('clip-note-input'), {
      target: { value: '00:12 到 00:25 速度曲线很顺滑，适合做片头。' },
    });
    fireEvent.click(screen.getByTestId('clip-save-btn'));

    // Saved clip persists and panel returns cleanly to Browse Mode (hiding mark-in/out & handles)
    const clipItem = await screen.findByTestId('video-clip-item');
    expect(clipItem.textContent).toContain('00:12 – 00:25');
    expect(clipItem.textContent).toContain('推镜转场参考');
    expect(clipItem.textContent).toContain('00:12 到 00:25 速度曲线很顺滑，适合做片头。');
    expect(screen.getByTestId('video-clip-count-badge').textContent).toContain('1 个片段');
    await waitFor(() => {
      expect(screen.queryByTestId('clip-mark-in-btn')).toBeNull();
      expect(screen.queryByTestId('clip-handle-start')).toBeNull();
    });

    const savedClipId = clipItem.getAttribute('data-clip-id')!;
    expect(savedClipId).toBeTruthy();

    // Play clip -> seeks to 12s, starts playback, and pauses automatically at 25s
    controls.setTime(90);
    fireEvent.click(screen.getByTestId(`clip-play-btn-${savedClipId}`));
    expect(controls.getTime()).toBe(12);
    expect(controls.playSpy).toHaveBeenCalled();

    controls.setTime(25.1);
    expect(controls.pauseSpy).toHaveBeenCalled();

    // Loop clip -> wraps playhead back to 12s when reaching 25s
    fireEvent.click(screen.getByTestId(`clip-loop-btn-${savedClipId}`));
    expect(screen.getByTestId(`clip-loop-btn-${savedClipId}`)).toHaveAttribute(
      'aria-pressed',
      'true',
    );
    controls.setTime(25.1);
    expect(controls.getTime()).toBe(12);

    // Edit clip -> enters Marking Mode with handles pre-positioned at [12, 25] & persists revised note
    fireEvent.click(screen.getByTestId(`clip-edit-btn-${savedClipId}`));
    expect(screen.getByTestId('clip-handle-start')).toHaveAttribute('aria-valuenow', '12');
    expect(screen.getByTestId('clip-handle-end')).toHaveAttribute('aria-valuenow', '25');
    fireEvent.change(screen.getByTestId('clip-note-input'), {
      target: { value: '修订：加入暗角与暖色反光。' },
    });
    fireEvent.click(screen.getByTestId('clip-save-btn'));

    await waitFor(() => {
      expect(screen.getByTestId('video-clip-item').textContent).toContain(
        '修订：加入暗角与暖色反光。',
      );
    });

    // Delete clip -> disappears from source detail page
    fireEvent.click(screen.getByTestId(`clip-delete-btn-${savedClipId}`));
    await waitFor(() => {
      expect(screen.queryByTestId('video-clip-item')).toBeNull();
    });
  });

  it('supports dragging left/right trim handles, sliding the selection window, live video frame scrubbing, keyboard fine-tuning, and I/O shortcuts', async () => {
    stubCanvasFrameCapture();
    const biliAsset = makeBilibiliBoundVideoAsset();
    mock.seedAssets([biliAsset]);
    useLibraryStore.setState({ assets: [biliAsset], allAssets: [biliAsset] });

    const Host: React.FC = () => {
      const liveAsset = useLibraryStore((s) => s.allAssets.find((a) => a.id === biliAsset.id))!;
      return <SocialPostViewer asset={liveAsset} />;
    };

    render(<Host />);

    const video = screen.getByTestId('bound-local-video-player') as HTMLVideoElement;
    const controls = configureVideoMetrics(video, { currentTime: 30, duration: 180 });
    fireEvent(video, new Event('loadedmetadata'));

    // Enter Marking Mode -> default [30, 35] on 180s video
    fireEvent.click(screen.getByTestId('clip-new-btn'));
    const timeline = screen.getByTestId('video-clip-timeline');
    // Timeline spans x=[100..460] (width=360px -> 2px per second on a 180s video)
    stubTimelineRect(timeline, 360, 100);

    // 1. Drag right handle from 35s (x=170) to 75s (x=250) -> updates end time & seeks video live
    const endHandle = screen.getByTestId('clip-handle-end');
    fireEvent.pointerDown(endHandle, { clientX: 170, button: 0, pointerId: 1 });
    fireEvent.pointerMove(window, { clientX: 250, pointerId: 1 });
    expect(screen.getByTestId('clip-trim-guide').textContent).toContain('正在拖动右拉手调整终点');
    expect(controls.getTime()).toBe(75);
    fireEvent.pointerUp(window, { clientX: 250, pointerId: 1 });
    expect((screen.getByTestId('clip-end-input') as HTMLInputElement).value).toBe('01:15');

    // 2. Drag left handle from 30s (x=160) to 15s (x=130) -> updates start time & seeks video live
    const startHandle = screen.getByTestId('clip-handle-start');
    fireEvent.pointerDown(startHandle, { clientX: 160, button: 0, pointerId: 2 });
    fireEvent.pointerMove(window, { clientX: 130, pointerId: 2 });
    expect(screen.getByTestId('clip-trim-guide').textContent).toContain('正在拖动左拉手调整起点');
    expect(controls.getTime()).toBe(15);
    fireEvent.pointerUp(window, { clientX: 130, pointerId: 2 });
    expect((screen.getByTestId('clip-start-input') as HTMLInputElement).value).toBe('00:15');

    // 3. Drag left handle past right handle (x=400 -> 150s) -> clamps cleanly without inverting (<= 74s)
    fireEvent.pointerDown(startHandle, { clientX: 130, button: 0, pointerId: 3 });
    fireEvent.pointerMove(window, { clientX: 400, pointerId: 3 });
    fireEvent.pointerUp(window, { clientX: 400, pointerId: 3 });
    expect((screen.getByTestId('clip-start-input') as HTMLInputElement).value).toBe('01:14');
    expect((screen.getByTestId('clip-end-input') as HTMLInputElement).value).toBe('01:15');

    // Reset start back to 20s using keyboard/I shortcut after moving playhead
    controls.setTime(20);
    fireEvent.keyDown(window, { key: 'i' });
    expect((screen.getByTestId('clip-start-input') as HTMLInputElement).value).toBe('00:20');

    // Move playhead to 50s and press O shortcut -> sets end to 00:50 (30s span)
    controls.setTime(50);
    fireEvent.keyDown(window, { key: 'o' });
    expect((screen.getByTestId('clip-end-input') as HTMLInputElement).value).toBe('00:50');

    // 4. Drag middle selection window right by +40px (+20s) -> slides [20, 50] to [40, 70] preserving 30s span
    const moveBody = screen.getByTestId('clip-range-move-body');
    fireEvent.pointerDown(moveBody, { clientX: 170, button: 0, pointerId: 4 });
    fireEvent.pointerMove(window, { clientX: 210, pointerId: 4 });
    expect(screen.getByTestId('clip-trim-guide').textContent).toContain('正在平移截取区间');
    fireEvent.pointerUp(window, { clientX: 210, pointerId: 4 });
    expect((screen.getByTestId('clip-start-input') as HTMLInputElement).value).toBe('00:40');
    expect((screen.getByTestId('clip-end-input') as HTMLInputElement).value).toBe('01:10');

    // 5. Keyboard fine-tuning on trim handles (Shift+Arrow nudges by 5s, Arrow nudges by 1s)
    fireEvent.keyDown(startHandle, { key: 'ArrowLeft', shiftKey: true });
    expect((screen.getByTestId('clip-start-input') as HTMLInputElement).value).toBe('00:35');
    fireEvent.keyDown(endHandle, { key: 'ArrowRight' });
    expect((screen.getByTestId('clip-end-input') as HTMLInputElement).value).toBe('01:11');

    // Save trimmed clip with a title and verify persisted range
    fireEvent.change(screen.getByTestId('clip-title-input'), {
      target: { value: '拉手截取测试' },
    });
    fireEvent.click(screen.getByTestId('clip-save-btn'));
    const savedItem = await screen.findByTestId('video-clip-item');
    expect(savedItem.textContent).toContain('00:35 – 01:11');
  });

  it('rejects empty title and note even when end > start, and blurs focused inputs before closing composer on Escape', async () => {
    stubCanvasFrameCapture();
    const biliAsset = makeBilibiliBoundVideoAsset();
    mock.seedAssets([biliAsset]);
    useLibraryStore.setState({ assets: [biliAsset], allAssets: [biliAsset] });

    render(<SocialPostViewer asset={biliAsset} />);
    const video = screen.getByTestId('bound-local-video-player') as HTMLVideoElement;
    configureVideoMetrics(video, { currentTime: 10, duration: 180 });
    fireEvent(video, new Event('loadedmetadata'));

    fireEvent.click(screen.getByTestId('clip-new-btn'));
    expect((screen.getByTestId('clip-start-input') as HTMLInputElement).value).toBe('00:10');
    expect((screen.getByTestId('clip-end-input') as HTMLInputElement).value).toBe('00:15');

    // Clicking save with blank title and blank note must fail validation (contract alignment)
    fireEvent.click(screen.getByTestId('clip-save-btn'));
    expect(screen.getByTestId('clip-validation-error').textContent).toContain('至少一项非空');
    expect(screen.queryByTestId('video-clip-item')).toBeNull();

    // Pressing Escape while typing inside textarea blurs first without closing composer
    const noteInput = screen.getByTestId('clip-note-input') as HTMLTextAreaElement;
    noteInput.focus();
    fireEvent.change(noteInput, { target: { value: '草稿内容不应丢失' } });
    fireEvent.keyDown(noteInput, { key: 'Escape' });
    expect(screen.getByTestId('video-clip-editor')).toBeInTheDocument();
    expect(document.activeElement).not.toBe(noteInput);

    // Pressing Escape a second time (when no input is focused) closes the composer
    fireEvent.keyDown(window, { key: 'Escape' });
    await waitFor(() => {
      expect(screen.queryByTestId('video-clip-editor')).toBeNull();
    });
  });

  it('clears pending cross-panel clip seek and shows a toast when local video is not yet downloaded', async () => {
    const clipId = '40000000-0000-4000-8000-000000000088';
    const streamingOnly = makeBilibiliBoundVideoAsset({
      id: '30000000-0000-4000-8000-000000000088',
      fileName: 'stream.md',
      mimeType: 'text/markdown',
      isLocalOriginalCached: false,
      richMetadata: {
        ...makeBilibiliBoundVideoAsset().richMetadata,
        videoClipAnnotations: [
          {
            id: clipId,
            startSeconds: 10,
            endSeconds: 20,
            title: '仅在线书签片段',
            note: '待下载播放',
            colorHex: '#2A60E0',
            hasThumbnail: false,
            createdAt: 1000,
            updatedAt: 1000,
          },
        ],
      },
    });
    mock.seedAssets([streamingOnly]);
    useLibraryStore.setState({ assets: [streamingOnly], allAssets: [streamingOnly] });
    useCoordinatorStore.getState().requestVideoClipSeek({
      assetId: streamingOnly.id,
      clipId,
      startSeconds: 10,
      endSeconds: 20,
      autoplay: true,
    });

    render(<SocialPostViewer asset={streamingOnly} />);

    await waitFor(() => {
      expect(useCoordinatorStore.getState().pendingVideoClipSeek).toBeNull();
    });
    expect(
      useCoordinatorStore
        .getState()
        .toasts.some((t) => t.message.includes('请先下载视频到本地')),
    ).toBe(true);
  });

  it('supports clip annotations on downloaded generic web video bookmarks and standalone local videos while preserving Escape safety', async () => {
    stubCanvasFrameCapture();
    const localVideo: AssetRecord = {
      id: '30000000-0000-4000-8000-000000000002',
      contentHash: 'hash-local-vid',
      folderID: null,
      mediaKind: 'video',
      mimeType: 'video/mp4',
      title: '本地材质演示.mp4',
      fileName: '本地材质演示.mp4',
      notes: '',
      tags: [],
      suggestedTags: [],
      rating: 0,
      pixelWidth: 1920,
      pixelHeight: 1080,
      durationSeconds: 90,
      fileSizeBytes: 12 * 1024 * 1024,
      dominantColors: [],
      waveformPeaks: [],
      pinnedOffline: true,
      isLocalOriginalCached: true,
      isTrashed: false,
      createdAt: 1000,
      updatedAt: 1000,
      updatedHLC: 1,
    };
    mock.seedAssets([localVideo]);
    useLibraryStore.setState({ assets: [localVideo], allAssets: [localVideo] });
    useCoordinatorStore.setState({ quickLookAssetId: localVideo.id, inspectorOpen: false });

    render(<QuickLookOverlay />);

    const video = screen.getByTestId('quicklook-local-video') as HTMLVideoElement;
    configureVideoMetrics(video, { currentTime: 15, duration: 90 });
    fireEvent(video, new Event('loadedmetadata'));

    // Open clip composer, press Escape -> closes ONLY composer, Quick Look stays open!
    fireEvent.click(screen.getByTestId('clip-new-btn'));
    expect(screen.getByTestId('video-clip-editor')).toBeInTheDocument();
    expect(screen.getByTestId('clip-handle-start')).toBeInTheDocument();
    expect(screen.getByTestId('clip-handle-end')).toBeInTheDocument();

    fireEvent.keyDown(window, { key: 'Escape' });
    await waitFor(() => {
      expect(screen.queryByTestId('video-clip-editor')).toBeNull();
    });
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(localVideo.id);

    // Save a clip on the standalone local video
    fireEvent.click(screen.getByTestId('clip-new-btn'));
    fireEvent.change(screen.getByTestId('clip-note-input'), {
      target: { value: '高光反射细节' },
    });
    fireEvent.click(screen.getByTestId('clip-save-btn'));

    const item = await screen.findByTestId('video-clip-item');
    expect(item.textContent).toContain('00:15 – 00:20');
    expect(item.textContent).toContain('高光反射细节');
  });

  it('shows compact clip summary in Inspector and clicking opens Quick Look with seek request', async () => {
    const clipId = '40000000-0000-4000-8000-000000000099';
    const biliAsset = makeBilibiliBoundVideoAsset({
      richMetadata: {
        ...makeBilibiliBoundVideoAsset().richMetadata,
        videoClipAnnotations: [
          {
            id: clipId,
            startSeconds: 30,
            endSeconds: 44,
            title: '高燃剪辑段',
            note: '鼓点卡点转场',
            colorHex: '#2A60E0',
            hasThumbnail: false,
            createdAt: 1000,
            updatedAt: 1000,
          },
        ],
      },
    });
    mock.seedAssets([biliAsset]);
    useLibraryStore.setState({ assets: [biliAsset], allAssets: [biliAsset] });
    useCoordinatorStore.setState({
      selectedAssetIds: [biliAsset.id],
      lastSelectedAssetId: biliAsset.id,
      quickLookAssetId: null,
    });

    render(<InspectorView />);

    fireEvent.click(screen.getByTestId('inspector-group-toggle-sourceMedia'));
    const summary = screen.getByTestId('inspector-video-clips-summary');
    expect(summary.textContent).toContain('00:30 – 00:44');
    expect(summary.textContent).toContain('高燃剪辑段');

    fireEvent.click(screen.getByTestId(`inspector-clip-item-${clipId}`));
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(biliAsset.id);
    expect(useCoordinatorStore.getState().pendingVideoClipSeek).toMatchObject({
      assetId: biliAsset.id,
      clipId,
      startSeconds: 30,
      endSeconds: 44,
      autoplay: true,
    });
  });
});
