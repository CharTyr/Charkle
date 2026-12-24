import { msToCocoaSeconds, type FolderRecord, type AssetRecord, type SmartFolderRecord, type MoodboardDocument } from '../types/domain';
import { InMemoryMockTransport, makeSvgDataUrl } from '../api/transport';

InMemoryMockTransport.testLibrary = () => {
  const textContent = new Map<string, string>();
  const thumbs = new Map<string, string>();
  const now = msToCocoaSeconds(Date.now());
  const fUi: FolderRecord = {
    id: '10000000-0000-4000-8000-000000000001',
    name: 'UI Inspiration',
    parentID: null,
    sortOrder: 0,
    assetCount: 2,
    colorHex: '#2A60E0',
    customSymbol: 'sf:paintbrush.fill',
    createdAt: now,
    updatedAt: now,
  };
  const fTypo: FolderRecord = {
    id: '10000000-0000-4000-8000-000000000002',
    name: 'Typography',
    parentID: fUi.id,
    sortOrder: 0,
    assetCount: 1,
    colorHex: '#E04F44',
    customSymbol: null,
    createdAt: now,
    updatedAt: now,
  };
  const folders = [fUi, fTypo];

  const a1: AssetRecord = {
    id: '20000000-0000-4000-8000-000000000001',
    contentHash: 'hash1',
    folderID: null,
    mediaKind: 'image',
    mimeType: 'image/png',
    title: '暖调建筑海报参考',
    fileName: 'warm-poster.png',
    notes: '低角度自然光阴影与瑞士排版节奏',
    tags: ['海报', '暖色调', '建筑'],
    suggestedTags: ['editorial'],
    rating: 5,
    pixelWidth: 1200,
    pixelHeight: 1600,
    fileSizeBytes: 245_000,
    dominantColors: [
      { hex: '#BA6B55', l: 55, a: 28, b: 22, proportion: 0.55 },
      { hex: '#F2ECE3', l: 93, a: 1, b: 5, proportion: 0.45 },
    ],
    waveformPeaks: [],
    richMetadata: {
      photoExif: {
        cameraMake: 'Fujifilm',
        cameraModel: 'X-T5',
        lensModel: 'XF35mmF1.4 R',
        exposureTime: '1/250s',
        fNumber: 2.0,
        iso: 160,
        focalLengthMM: 35,
      },
      aiGeneration: {
        generator: 'ComfyUI',
        prompt: 'warm limestone courtyard, morning shadow, minimalist architecture',
        negativePrompt: 'blurry, oversaturated',
        modelName: 'flux1-dev',
        sampler: 'euler',
        steps: 24,
        cfgScale: 6.5,
        seed: '424242',
        loras: ['arch_light_v2'],
        extraParameters: {},
      },
    },
    pinnedOffline: true,
    isLocalOriginalCached: true,
    isTrashed: false,
    createdAt: now - 3600,
    updatedAt: now - 3600,
    updatedHLC: 1,
  };
  const a2: AssetRecord = {
    id: '20000000-0000-4000-8000-000000000002',
    contentHash: 'hash2',
    folderID: fUi.id,
    mediaKind: 'webBookmark',
    mimeType: 'text/uri-list',
    title: 'tauri-apps/tauri',
    fileName: 'tauri-apps-tauri.url',
    notes: 'Build smaller, faster, and more secure desktop applications',
    tags: ['GitHub', 'Rust'],
    suggestedTags: [],
    rating: 4,
    pixelWidth: 1280,
    pixelHeight: 640,
    fileSizeBytes: 120,
    dominantColors: [{ hex: '#2A60E0', l: 44, a: 18, b: -58, proportion: 1.0 }],
    waveformPeaks: [],
    sourceURL: 'https://github.com/tauri-apps/tauri',
    sourceDomain: 'github.com',
    richMetadata: {
      githubRepo: {
        owner: 'tauri-apps',
        repo: 'tauri',
        fullName: 'tauri-apps/tauri',
        description: 'Build smaller, faster, and more secure desktop applications.',
        language: 'Rust',
        stars: 92000,
        forks: 2800,
        openIssues: 420,
        license: 'MIT / Apache-2.0',
        topics: ['rust', 'webview', 'desktop'],
        readmeMarkdown: '# Tauri\n\nBuild native Windows desktop applications with Rust + WebView2.',
      },
    },
    pinnedOffline: false,
    isLocalOriginalCached: true,
    isTrashed: false,
    createdAt: now - 1800,
    updatedAt: now - 1800,
    updatedHLC: 2,
  };
  const a3: AssetRecord = {
    id: '20000000-0000-4000-8000-000000000003',
    contentHash: 'hash3',
    folderID: fTypo.id,
    mediaKind: 'document',
    mimeType: 'text/markdown',
    title: '设计系统笔记',
    fileName: 'design-notes.md',
    notes: '中英文排版与中性画布原则',
    tags: ['排版'],
    suggestedTags: [],
    rating: 4,
    pixelWidth: 800,
    pixelHeight: 1000,
    fileSizeBytes: 1024,
    dominantColors: [{ hex: '#1E2024', l: 13, a: 0, b: -2, proportion: 1.0 }],
    waveformPeaks: [],
    richMetadata: {
      isMarkdown: true,
      textExcerpt: '# Charkle\n\n90–95% 中性画布，作品绝对主角。',
    },
    pinnedOffline: false,
    isLocalOriginalCached: true,
    isTrashed: false,
    createdAt: now - 900,
    updatedAt: now - 900,
    updatedHLC: 3,
  };
  const a4: AssetRecord = {
    id: '20000000-0000-4000-8000-000000000004',
    contentHash: 'hash4',
    folderID: fUi.id,
    mediaKind: 'image',
    mimeType: 'image/png',
    title: '超长信息图预览',
    fileName: 'long-strip-ui.png',
    notes: '长条形网页落地页截图',
    tags: ['landing-page'],
    suggestedTags: [],
    rating: 5,
    pixelWidth: 800,
    pixelHeight: 2800,
    fileSizeBytes: 620_000,
    dominantColors: [{ hex: '#3D5A80', l: 38, a: -2, b: -24, proportion: 1.0 }],
    waveformPeaks: [],
    pinnedOffline: false,
    isLocalOriginalCached: true,
    isTrashed: false,
    createdAt: now - 300,
    updatedAt: now - 300,
    updatedHLC: 4,
  };

  const assets = [a1, a2, a3, a4];
  textContent.set(a3.id, '# Charkle 设计系统笔记\n\n- 90–95% 中性画布\n- 严禁紫罗兰渐变\n- 4pt 网格与同心圆角');
  thumbs.set(a1.id, makeSvgDataUrl('#BA6B55', '#F2ECE3', a1.title, 400, 533));
  thumbs.set(a2.id, makeSvgDataUrl('#141824', '#2A60E0', a2.title, 520, 260));
  thumbs.set(a3.id, makeSvgDataUrl('#1E2024', '#5B8DEF', a3.title, 400, 500));
  thumbs.set(a4.id, makeSvgDataUrl('#192438', '#4E7D96', a4.title, 400, 1400));

  const smartFolders: SmartFolderRecord[] = [
    {
      id: '30000000-0000-4000-8000-000000000001',
      name: '高分精选',
      colorHex: '#2A60E0',
      rule: {
        matchMode: 'all',
        tags: [],
        descriptionQuery: '',
        colorHexes: [],
        colorTolerance: 24,
        mediaKinds: [],
        minRating: 5,
      },
      sortOrder: 0,
      createdAt: now,
      updatedAt: now,
    },
  ];

  const boards: MoodboardDocument[] = [
    {
      id: '40000000-0000-4000-8000-000000000001',
      title: '光、纸与泥 · Light, Paper & Clay',
      subtitle: '材质与构图参考',
      mode: { freeform: {} },
      nodes: [],
      connectors: [],
      inkStrokes: [],
      extractedPalette: a1.dominantColors,
      candidateAssetIDs: [a1.id],
      pinnedOffline: false,
      viewportCenter: { x: 480, y: 320 },
      viewportZoom: 1,
      createdAt: now,
      updatedAt: now,
      updatedHLC: 1,
    },
  ];
  return { assets, folders, smartFolders, boards, thumbs, textContent };
};
