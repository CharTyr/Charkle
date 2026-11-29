import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { App } from '../App';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import {
  applyAccentToDocument,
  applyWorkspaceTintToDocument,
  contrastRatio,
  deriveFluentAccentPalette,
  deriveWorkspaceTintPalette,
  relativeLuminance,
} from '../design-system';
import {
  DEFAULT_INSPECTOR_CARD_ORDER,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
  useSyncAIStore,
} from '../stores';
import { createDefaultFilterCriteria } from '../types/domain';

interface NodeFsLike {
  existsSync: (p: string) => boolean;
  readFileSync: (p: string, encoding: 'utf8') => string;
  readdirSync: (p: string, opts: { withFileTypes: true }) => Array<{
    name: string;
    isDirectory: () => boolean;
    isFile: () => boolean;
  }>;
}

interface NodePathLike {
  resolve: (...segments: string[]) => string;
  join: (...segments: string[]) => string;
}

async function loadNodeFsAndPath(): Promise<{ fs: NodeFsLike; path: NodePathLike; cwd: string }> {
  const fsSpec = 'node:fs';
  const pathSpec = 'node:path';
  const fs = (await import(/* @vite-ignore */ fsSpec)) as NodeFsLike;
  const path = (await import(/* @vite-ignore */ pathSpec)) as NodePathLike;
  const cwd = (globalThis as { process?: { cwd: () => string } }).process?.cwd() ?? '.';
  return { fs, path, cwd };
}

function collectSourceFiles(
  fs: NodeFsLike,
  path: NodePathLike,
  rootDir: string,
  acc: string[] = [],
): string[] {
  for (const entry of fs.readdirSync(rootDir, { withFileTypes: true })) {
    const full = path.join(rootDir, entry.name);
    if (entry.isDirectory()) {
      collectSourceFiles(fs, path, full, acc);
    } else if (entry.isFile() && /\.(ts|tsx|css)$/.test(entry.name)) {
      acc.push(full);
    }
  }
  return acc;
}

function parseHexToRgb(hex: string): [number, number, number] {
  const cleaned = hex.replace('#', '');
  return [
    Number.parseInt(cleaned.slice(0, 2), 16),
    Number.parseInt(cleaned.slice(2, 4), 16),
    Number.parseInt(cleaned.slice(4, 6), 16),
  ];
}

function rgbToHsl(r: number, g: number, b: number): [number, number, number] {
  const rn = r / 255;
  const gn = g / 255;
  const bn = b / 255;
  const max = Math.max(rn, gn, bn);
  const min = Math.min(rn, gn, bn);
  const d = max - min;
  const l = (max + min) / 2;
  let h = 0;
  let s = 0;
  if (d !== 0) {
    s = d / (1 - Math.abs(2 * l - 1));
    if (max === rn) h = ((gn - bn) / d) % 6;
    else if (max === gn) h = (bn - rn) / d + 2;
    else h = (rn - gn) / d + 4;
    h *= 60;
    if (h < 0) h += 360;
  }
  return [h, s, l];
}

function resetAllStores() {
  useCoordinatorStore.setState({
    themeMode: 'light',
    accentSource: 'studio',
    workspaceTintSource: 'backdrop',
    surfaceState: null,
    sidebarOpen: true,
    sidebarCollapsed: false,
    searchFocusNonce: 0,
    inspectorOpen: true,
    inspectorTab: 'info',
    inspectorCardOrder: [...DEFAULT_INSPECTOR_CARD_ORDER],
    visualFilterBarOpen: false,
    layoutMode: 'verticalMasonry',
    cardScale: 236,
    destination: { type: 'allItems' },
    selectedAssetIds: [],
    lastSelectedAssetId: null,
    quickLookAssetId: null,
    quickLookOriginRect: null,
    pendingGalleryReveal: null,
    jumpOpen: false,
    captureOpen: false,
    settingsOpen: false,
    settingsTab: 'general',
    onboardingOpen: false,
    onboardingDone: true,
    onboardingStep: 0,
    resumeOnboardingOnSettingsClose: false,
    moodboardGeneratorOpen: false,
    activeMoodboardId: null,
    toasts: [],
  });
  useLibraryStore.setState({
    assets: [],
    allAssets: [],
    folders: [],
    smartFolders: [],
    tagCounts: [],
    inboxCount: 0,
    criteria: createDefaultFilterCriteria(),
    semanticSearch: false,
    loading: false,
    bootstrapped: false,
    error: null,
  });
  useMoodboardStore.setState({
    boards: [],
    activeBoard: null,
    candidatePool: [],
    selectedNodeIds: [],
    historyPast: [],
    historyFuture: [],
    loading: false,
    curating: false,
  });
  useSyncAIStore.setState({
    syncConfig: null,
    syncStatus: null,
    cacheStats: null,
    syncing: false,
    migrating: false,
    aiState: null,
    typesafeState: null,
    agentState: null,
    diagnostics: null,
  });
}

describe('Fluent 2 Desktop Redesign Architecture & Regressions', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    localStorage.clear();
    document.documentElement.removeAttribute('data-backdrop');
    document.documentElement.removeAttribute('data-accent-source');
    document.documentElement.removeAttribute('data-workspace-tint');
    document.documentElement.removeAttribute('data-theme');
    document.documentElement.classList.remove('dark');
    for (const prop of [
      '--accent',
      '--accent-hover',
      '--accent-pressed',
      '--accent-soft',
      '--accent-ring',
      '--accent-text',
      '--win-workspace-rail',
      '--win-workspace-top',
      '--win-workspace-canvas',
      '--win-workspace-inspector',
      '--win-workspace-mica-rail',
      '--win-workspace-mica-top',
      '--win-workspace-mica-canvas',
      '--win-workspace-mica-inspector',
      '--win-workspace-nav-selected',
      '--win-workspace-search',
      '--win-workspace-search-hover',
      '--win-workspace-card',
      '--win-workspace-card-solid',
      '--win-workspace-field',
      '--win-acrylic-header-bg',
      '--win-acrylic-bar-bg',
    ]) {
      document.documentElement.style.removeProperty(prop);
    }
    mock = new InMemoryMockTransport(true);
    setTransport(mock);
    resetAllStores();
  });

  // -------------------------------------------------------------------------
  // 1. Single-Entry Uniqueness across <App /> Shell (§3.3)
  // -------------------------------------------------------------------------

  it('keeps search, inspector, and settings in the titlebar and sync in the workspace footer', async () => {
    render(<App />);

    await waitFor(() => {
      expect(screen.getByTestId('gallery-stage')).toBeInTheDocument();
    });

    const sidebar = screen.getByRole('complementary', { name: '主导航侧边栏' });
    const titlebar = document.querySelector<HTMLElement>('header.charkle-mica-titlebar')!;
    const statusBar = screen.getByRole('contentinfo', { name: '工作区状态栏' });
    const galleryStage = screen.getByTestId('gallery-stage');
    expect(titlebar).not.toBeNull();

    const searchInputs = screen.getAllByRole('textbox', { name: '搜索素材' });
    expect(searchInputs).toHaveLength(1);
    expect(sidebar.contains(searchInputs[0])).toBe(false);
    expect(titlebar.contains(searchInputs[0])).toBe(true);
    expect(galleryStage.contains(searchInputs[0])).toBe(false);
    const searchShell = searchInputs[0].closest<HTMLElement>('.win-workspace-search');
    expect(searchShell).not.toBeNull();
    expect(searchShell!.className).toContain('rounded-[var(--win-radius-search)]');
    expect(searchShell!.className).not.toContain('rounded-full');
    const jumpTrigger = within(titlebar).getByRole('button', { name: '打开命令面板' });
    expect(jumpTrigger.className).toContain('rounded-[var(--win-radius-control)]');
    expect(jumpTrigger.className).not.toContain('rounded-full');

    // Exactly 1 Inspector toggle button, housed inside the slim right-column Titlebar only
    const inspectorToggles = screen.getAllByRole('button', { name: /^(隐藏|显示)检查器$/ });
    expect(inspectorToggles).toHaveLength(1);
    expect(titlebar.contains(inspectorToggles[0])).toBe(true);
    expect(galleryStage.contains(inspectorToggles[0])).toBe(false);

    const settingsBtns = screen.getAllByRole('button', { name: '打开设置中心' });
    expect(settingsBtns).toHaveLength(1);
    expect(titlebar.contains(settingsBtns[0])).toBe(true);

    const syncBtns = screen.getAllByRole('button', { name: '同步状态' });
    expect(syncBtns).toHaveLength(1);
    expect(statusBar.contains(syncBtns[0])).toBe(true);
    expect(within(statusBar).getByText(/\d+ 项素材/)).toBeInTheDocument();

    fireEvent.click(syncBtns[0]);
    expect(await screen.findByText('本地待传队列')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: '配置云端同步…' }));
    expect(useCoordinatorStore.getState().settingsTab).toBe('sync');
    act(() => useCoordinatorStore.getState().closeSettings());

    // Streamlined Sidebar, Titlebar, Gallery Header & Inspector contracts:
    expect(screen.getByTestId('sidebar-capture-split-btn')).toHaveTextContent('采集 / 导入');
    expect(within(titlebar).getByRole('button', { name: '打开命令面板' })).toHaveTextContent('Ctrl+J');
    expect(within(sidebar).getByText('探索与情绪板')).toBeInTheDocument();
    expect(within(sidebar).queryByText('灵感发现')).toBeNull();
    expect(within(sidebar).getByText('智能文件夹')).toBeInTheDocument();
    act(() => {
      useLibraryStore.setState({ smartFolders: [] });
    });
    expect(within(sidebar).queryByText('智能文件夹')).toBeNull();
    expect(within(sidebar).queryByText('定义规则自动归集素材')).toBeNull();
    // <= 10 tags render flat without secondary "最近常用" / "高频标签" subheadings
    expect(within(sidebar).queryByText('最近常用')).toBeNull();
    expect(within(sidebar).queryByText('高频标签')).toBeNull();

    // 2. Titlebar drops low-frequency theme cycle icon (relocated to Settings & Ctrl+J command palette)
    expect(within(titlebar).queryByRole('button', { name: /主题/ })).toBeNull();

    // 3. Gallery header toolbar consolidates to 3 controls ([筛选] [排序] [视图 ▾]), dropping duplicate moodboard button
    const stickyHeader = screen.getByTestId('gallery-sticky-header');
    expect(within(stickyHeader).getByRole('button', { name: '筛选' })).toBeInTheDocument();
    expect(within(stickyHeader).getByTestId('gallery-view-menu-btn')).toHaveTextContent('视图');
    expect(within(stickyHeader).queryByRole('button', { name: '快速生成情绪板' })).toBeNull();
  });

  // -------------------------------------------------------------------------
  // 2. Ctrl+F workspace search and Ctrl+J command palette
  // -------------------------------------------------------------------------

  it('focuses titlebar search on Ctrl+F with the rail collapsed and still opens the command palette on Ctrl+J', async () => {
    useCoordinatorStore.setState({ sidebarCollapsed: true });
    render(<App />);

    await waitFor(() => {
      expect(screen.getByTestId('gallery-stage')).toBeInTheDocument();
    });

    const collapsedAside = screen.getByRole('complementary', { name: '主导航侧边栏' });
    expect(collapsedAside).toHaveAttribute('data-collapsed', 'true');
    expect(screen.getByTestId('sidebar-slot').style.width).toBe('76px');
    const searchInput = screen.getByRole('textbox', { name: '搜索素材' });

    fireEvent.keyDown(window, { key: 'f', ctrlKey: true });

    await waitFor(() => expect(searchInput).toHaveFocus());
    expect(collapsedAside).toHaveAttribute('data-collapsed', 'true');
    expect(screen.getByTestId('sidebar-slot').style.width).toBe('76px');

    searchInput.blur();
    fireEvent.keyDown(window, { key: 'j', ctrlKey: true });

    expect(useCoordinatorStore.getState().jumpOpen).toBe(true);
    const jumpModal = screen.getByTestId('jump-anywhere-modal');
    expect(jumpModal).toBeInTheDocument();
    expect(jumpModal.className).toContain('win-acrylic');

    const prevNonce = useCoordinatorStore.getState().searchFocusNonce;
    fireEvent.keyDown(window, { key: 'f', ctrlKey: true });
    expect(useCoordinatorStore.getState().searchFocusNonce).toBe(prevNonce);

    // Escape closes JumpAnywhereModal cleanly
    fireEvent.keyDown(window, { key: 'Escape' });
    await waitFor(() => {
      expect(screen.queryByTestId('jump-anywhere-modal')).not.toBeInTheDocument();
    });
  });

  // -------------------------------------------------------------------------
  // 3. Accent Strategy: Studio Cobalt Default, Windows Accent Toggle, WCAG >= 4.5:1 & Live Surface Updates
  // -------------------------------------------------------------------------

  it('defaults to Studio Cobalt, toggles Windows System Accent with WCAG >= 4.5:1 calibration across extremes, and reacts to live emitSurfaceState', async () => {
    // Default Studio Cobalt palettes
    expect(deriveFluentAccentPalette(null, false).accent).toBe('#2A60E0');
    expect(deriveFluentAccentPalette(null, true).accent).toBe('#5B8DEF');

    // Extreme light (#FFF200) and extreme dark (#0A0B0E) system colors calibrate to WCAG >= 4.5:1
    const lightGalleryLum = relativeLuminance(0xf6, 0xf6, 0xf5);
    const darkSurfaceLum = relativeLuminance(0x24, 0x26, 0x2c);

    for (const extremeHex of ['#FFF200', '#0A0B0E']) {
      for (const isDark of [false, true]) {
        const palette = deriveFluentAccentPalette(extremeHex, isDark);
        expect(palette.accent).toMatch(/^#[0-9A-F]{6}$/);
        const [ar, ag, ab] = parseHexToRgb(palette.accent);
        const [tr, tg, tb] = parseHexToRgb(palette.text);
        const accentLum = relativeLuminance(ar, ag, ab);
        const textLum = relativeLuminance(tr, tg, tb);
        const surfaceLum = isDark ? darkSurfaceLum : lightGalleryLum;

        expect(contrastRatio(accentLum, surfaceLum)).toBeGreaterThanOrEqual(4.5);
        expect(contrastRatio(accentLum, textLum)).toBeGreaterThanOrEqual(4.5);
      }
    }

    // Mount full <App />, open Settings -> General, and test toggle + live emitSurfaceState
    mock.mockSystemAccentHex = '#0078D4';
    render(<App />);

    await waitFor(() => {
      expect(useCoordinatorStore.getState().surfaceState?.systemAccentHex).toBe('#0078D4');
    });

    // Studio Cobalt stays active while accentSource === 'studio'
    expect(useCoordinatorStore.getState().accentSource).toBe('studio');
    expect(document.documentElement.style.getPropertyValue('--accent')).toBe('#2A60E0');

    // Open settings from the titlebar and toggle "跟随 Windows 系统强调色"
    fireEvent.click(screen.getByRole('button', { name: '打开设置中心' }));
    const accentSection = await screen.findByTestId('settings-accent-controls');
    expect(within(accentSection).getByTestId('settings-accent-swatch').textContent).toContain(
      '#2A60E0',
    );

    const followSwitch = within(accentSection).getByRole('switch', {
      name: '跟随 Windows 系统强调色',
    });
    expect(followSwitch).toHaveAttribute('aria-checked', 'false');

    fireEvent.click(followSwitch);
    expect(useCoordinatorStore.getState().accentSource).toBe('windows');
    expect(localStorage.getItem('charkle.win.accentSource')).toBe('windows');
    expect(within(accentSection).getByTestId('settings-accent-swatch').textContent).toContain(
      '#0078D4',
    );
    const expectedBlue = deriveFluentAccentPalette('#0078D4', false).accent;
    expect(document.documentElement.style.getPropertyValue('--accent')).toBe(expectedBlue);

    // Live Windows DWM accent change via emitSurfaceState updates swatch & :root tokens immediately
    act(() => {
      mock.emitSurfaceState({
        buildNumber: 26200,
        backdrop: 'mica',
        isDark: false,
        transparencyEnabled: true,
        animationsEnabled: true,
        snapLayoutsSupported: true,
        systemAccentHex: '#FFF200',
      });
    });

    await waitFor(() => {
      expect(useCoordinatorStore.getState().surfaceState?.systemAccentHex).toBe('#FFF200');
      expect(within(accentSection).getByTestId('settings-accent-swatch').textContent).toContain(
        '#FFF200',
      );
    });
    const expectedYellowLight = deriveFluentAccentPalette('#FFF200', false).accent;
    expect(document.documentElement.style.getPropertyValue('--accent')).toBe(expectedYellowLight);

    // Dark theme switch re-calibrates live system accent for Dark surfaces
    await act(async () => {
      await useCoordinatorStore.getState().setThemeMode('dark');
    });
    const expectedYellowDark = deriveFluentAccentPalette('#FFF200', true).accent;
    expect(document.documentElement.style.getPropertyValue('--accent')).toBe(expectedYellowDark);

    // applyAccentToDocument studio fallback restores Studio Dark Cobalt cleanly
    const studioRestored = applyAccentToDocument('studio', '#FFF200', true);
    expect(studioRestored.accent).toBe('#5B8DEF');
  });

  // -------------------------------------------------------------------------
  // 3b. Automatic Desktop Background Sampling & Unified Left/Center/Inspector Mica Surfaces
  // -------------------------------------------------------------------------

  it('auto-samples desktop background colors with WCAG >= 7:1 primary ink contrast, reacts live, and unifies Sidebar/Center/Inspector Mica surfaces', async () => {
    // 1. Monochrome / missing sources stay cleanly neutral
    expect(deriveWorkspaceTintPalette(null, true).sourceHex).toBeNull();
    expect(deriveWorkspaceTintPalette('#808080', true).sourceHex).toBeNull();
    expect(deriveWorkspaceTintPalette('#000000', false).sourceHex).toBeNull();

    // 2. Arbitrary colorful wallpapers preserve >= 7:1 primary text contrast in both Light and Dark
    const darkInkLum = relativeLuminance(0xf5, 0xf6, 0xf8);
    const lightInkLum = relativeLuminance(0x1b, 0x1b, 0x1b);
    for (const hex of ['#FF0000', '#00FF00', '#0000FF', '#FFF200', '#FF00FF', '#00FFFF', '#D97A3B', '#2E6E6B']) {
      for (const isDark of [false, true]) {
        const palette = deriveWorkspaceTintPalette(hex, isDark);
        expect(palette.sourceHex).toBe(hex);
        const inkLum = isDark ? darkInkLum : lightInkLum;
        for (const surfaceHex of [palette.rail, palette.top, palette.canvas, palette.inspector]) {
          const [sr, sg, sb] = parseHexToRgb(surfaceHex);
          expect(
            contrastRatio(inkLum, relativeLuminance(sr, sg, sb)),
            `contrast for ${hex} (isDark=${isDark}) surface ${surfaceHex}`,
          ).toBeGreaterThanOrEqual(7.0);
        }
        // Center and Inspector both carry translucent Mica calibration matching the left rail
        expect(palette.micaRail).toMatch(/\/\s*\d+%\)$/);
        expect(palette.micaCanvas).toMatch(/\/\s*\d+%\)$/);
        expect(palette.micaInspector).toMatch(/\/\s*\d+%\)$/);
      }
    }

    // 3. Mount <App /> in Dark mode and verify single-layer Mica surfaces across Left, Center & Detail
    useCoordinatorStore.setState({ themeMode: 'dark' });
    mock.mockDesktopBackdropHex = '#D97A3B';
    render(<App />);

    await waitFor(() => {
      expect(useCoordinatorStore.getState().surfaceState?.desktopBackdropHex).toBe('#D97A3B');
    });

    const expectedWarmDark = deriveWorkspaceTintPalette('#D97A3B', true);
    expect(document.documentElement.dataset.workspaceTint).toBe('backdrop');
    expect(document.documentElement.style.getPropertyValue('--win-workspace-rail')).toBe(expectedWarmDark.rail);
    expect(document.documentElement.style.getPropertyValue('--win-workspace-canvas')).toBe(expectedWarmDark.canvas);
    expect(document.documentElement.style.getPropertyValue('--win-workspace-inspector')).toBe(expectedWarmDark.inspector);
    expect(document.documentElement.style.getPropertyValue('--win-workspace-mica-canvas')).toBe(expectedWarmDark.micaCanvas);
    expect(document.documentElement.style.getPropertyValue('--win-workspace-mica-inspector')).toBe(expectedWarmDark.micaInspector);

    // Single-layer surface classes: Left sidebar, Topbar, Bottom status bar, Center gallery, and Right inspector
    const sidebar = screen.getByRole('complementary', { name: '主导航侧边栏' });
    const titlebar = document.querySelector<HTMLElement>('header.charkle-mica-titlebar')!;
    const statusBar = screen.getByRole('contentinfo', { name: '工作区状态栏' });
    const galleryStage = screen.getByTestId('gallery-stage');
    const inspector = screen.getByTestId('inspector-view');

    expect(sidebar.className).toContain('charkle-sidebar-surface');
    expect(titlebar.className).toContain('charkle-mica-chrome');
    expect(statusBar.className).toContain('charkle-workspace-status');
    expect(galleryStage.className).toContain('charkle-canvas-surface');
    expect(inspector.className).toContain('charkle-inspector-surface');
    // Zero double-alpha wrapper: outer gallery column must NOT also carry .charkle-mica-chrome
    expect(galleryStage.closest('.charkle-mica-chrome')).toBeNull();
    expect(inspector.closest('.charkle-mica-chrome')).toBeNull();

    // 4. Live wallpaper change updates all workspace panes immediately
    act(() => {
      mock.emitSurfaceState({
        buildNumber: 26200,
        backdrop: 'mica',
        isDark: true,
        transparencyEnabled: true,
        animationsEnabled: true,
        snapLayoutsSupported: true,
        systemAccentHex: '#0078D4',
        desktopBackdropHex: '#2B8A6E',
      });
    });

    const expectedForestDark = deriveWorkspaceTintPalette('#2B8A6E', true);
    await waitFor(() => {
      expect(document.documentElement.style.getPropertyValue('--win-workspace-canvas')).toBe(
        expectedForestDark.canvas,
      );
      expect(document.documentElement.style.getPropertyValue('--win-workspace-inspector')).toBe(
        expectedForestDark.inspector,
      );
    });

    // 5. Quick Look hosted Inspector keeps opaque wallpaper-tinted backdrop (never bleeds gallery behind)
    const firstId = useLibraryStore.getState().assets[0]?.id;
    expect(firstId).toBeTruthy();
    act(() => {
      useCoordinatorStore.getState().openQuickLook(firstId!);
    });
    const qlInspector = await screen.findByTestId('quicklook-inspector-view');
    expect(qlInspector.className).toContain('bg-[var(--win-workspace-inspector)]');
    expect(qlInspector.className).not.toContain('charkle-inspector-surface');
    act(() => {
      useCoordinatorStore.getState().closeQuickLook();
    });

    // 6. Settings toggle switches between automatic desktop backdrop tint and neutral frosted Mica
    fireEvent.click(screen.getByRole('button', { name: '打开设置中心' }));
    const tintSection = await screen.findByTestId('settings-backdrop-tint-controls');
    expect(within(tintSection).getByTestId('settings-backdrop-tint-swatch').textContent).toContain('#2B8A6E');
    const tintSwitch = within(tintSection).getByRole('switch', { name: '跟随桌面背景自动取色' });
    expect(tintSwitch).toHaveAttribute('aria-checked', 'true');

    fireEvent.click(tintSwitch);
    expect(useCoordinatorStore.getState().workspaceTintSource).toBe('neutral');
    expect(localStorage.getItem('charkle.win.workspaceTintSource')).toBe('neutral');
    expect(document.documentElement.dataset.workspaceTint).toBe('neutral');
    expect(within(tintSection).getByTestId('settings-backdrop-tint-swatch').textContent).toContain('中性');
    const neutralDark = applyWorkspaceTintToDocument('neutral', '#2B8A6E', '#0078D4', true);
    expect(document.documentElement.style.getPropertyValue('--win-workspace-canvas')).toBe(neutralDark.canvas);
  });

  // -------------------------------------------------------------------------
  // 4. Quick Look FLIP Origin Rect Capture from [data-asset-card-id]
  // -------------------------------------------------------------------------

  it('captures quickLookOriginRect from [data-asset-card-id] when opening Quick Look via double-click and Spacebar', async () => {
    render(<App />);

    const targetAssetId = '20000000-0000-4000-8000-000000000001';
    let cardEl: HTMLElement | null = null;
    await waitFor(() => {
      cardEl = document.querySelector<HTMLElement>(`[data-asset-card-id="${targetAssetId}"]`);
      expect(cardEl).not.toBeNull();
    });

    vi.spyOn(cardEl!, 'getBoundingClientRect').mockReturnValue({
      left: 120,
      top: 180,
      width: 240,
      height: 320,
      right: 360,
      bottom: 500,
      x: 120,
      y: 180,
      toJSON: () => ({}),
    });

    // 1. Double-clicking the asset card opens Quick Look with exact FLIP origin rect
    fireEvent.doubleClick(cardEl!);
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(targetAssetId);
    expect(useCoordinatorStore.getState().quickLookOriginRect).toEqual({
      left: 120,
      top: 180,
      width: 240,
      height: 320,
    });

    // 2. Closing Quick Look and pressing Spacebar on selected asset re-captures exact FLIP origin rect
    act(() => {
      useCoordinatorStore.getState().closeQuickLook();
      useCoordinatorStore.getState().setSelection([targetAssetId], targetAssetId);
    });
    expect(useCoordinatorStore.getState().quickLookAssetId).toBeNull();

    fireEvent.keyDown(window, { key: ' ', code: 'Space' });
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(targetAssetId);
    expect(useCoordinatorStore.getState().quickLookOriginRect).toEqual({
      left: 120,
      top: 180,
      width: 240,
      height: 320,
    });
  });

  // -------------------------------------------------------------------------
  // 5. Static CSS & Architecture Guardrails (tokens.css + src/ tree)
  // -------------------------------------------------------------------------

  it('enforces static Fluent 2 CSS and architecture guardrails across tokens.css and src/', async () => {
    const { fs, path, cwd } = await loadNodeFsAndPath();
    const tokensPath = path.resolve(cwd, 'src/design-system/tokens.css');
    const tokensCss = fs.readFileSync(tokensPath, 'utf8');
    const strippedCss = tokensCss.replace(/\/\*[\s\S]*?\*\//g, '');

    // 1. Zero `transition: all` or `transition-property: all`
    expect(strippedCss).not.toMatch(/transition(?:-property)?\s*:\s*[^;]*\ball\b/i);

    // 2. Zero per-frame `width` transitions on drawer slots/content
    const drawerSlotBlock = strippedCss.match(/\.charkle-drawer-slot\s*\{[^}]*\}/);
    expect(drawerSlotBlock).not.toBeNull();
    expect(drawerSlotBlock![0]).not.toMatch(/transition/i);
    expect(drawerSlotBlock![0]).not.toMatch(/\bwidth\b/i);

    const drawerContentBlock = strippedCss.match(/\.win-drawer-content\s*\{[^}]*\}/);
    expect(drawerContentBlock).not.toBeNull();
    expect(drawerContentBlock![0]).not.toMatch(/\bwidth\b/i);

    // 3. Explicit `backdrop-filter: none` under BOTH prefers-reduced-transparency AND solidFallback
    const rtmMatch = strippedCss.match(
      /@media\s*\(prefers-reduced-transparency:\s*reduce\)\s*\{[\s\S]*?\n\}/,
    );
    expect(rtmMatch).not.toBeNull();
    for (const cls of ['.win-acrylic', '.win-acrylic-header', '.win-acrylic-dark']) {
      expect(rtmMatch![0]).toContain(cls);
    }
    expect(rtmMatch![0]).toContain('.charkle-canvas-surface');
    expect(rtmMatch![0]).toContain('.charkle-inspector-surface');
    expect(rtmMatch![0]).toContain('.charkle-workspace-status');
    expect((rtmMatch![0].match(/backdrop-filter:\s*none/g) ?? []).length).toBeGreaterThanOrEqual(3);

    // Zero hardcoded fixed dark teal hexes in tokens.css (all tinting comes from live desktop backdrop)
    for (const fixedTeal of ['#102322', '#142C2B', '#274441', '#2E4F4B']) {
      expect(strippedCss.toUpperCase()).not.toContain(fixedTeal);
    }

    for (const cls of ['.win-acrylic', '.win-acrylic-header', '.win-acrylic-dark']) {
      const escaped = cls.replace('.', '\\.');
      const fallbackRegex = new RegExp(
        `:root\\[data-backdrop="solidFallback"\\]\\s+${escaped}\\s*\\{[^}]*backdrop-filter:\\s*none`,
      );
      expect(strippedCss, `solidFallback rule for ${cls} must disable backdrop-filter`).toMatch(
        fallbackRegex,
      );
    }

    // 4. Zero violet / purple chrome hexes in tokens.css (hue 260°-325° with saturation >= 20%)
    const hexMatches = strippedCss.match(/#[0-9a-fA-F]{6}\b/g) ?? [];
    expect(hexMatches.length).toBeGreaterThan(10);
    for (const hex of hexMatches) {
      const [r, g, b] = parseHexToRgb(hex);
      const [h, s] = rgbToHsl(r, g, b);
      const isViolet = s >= 0.2 && h >= 260 && h <= 325;
      expect(isViolet, `Forbidden violet chrome hex ${hex} (hsl ${h.toFixed(1)}°, ${(s * 100).toFixed(0)}%)`).toBe(
        false,
      );
    }

    // 5. Zero retired lens file or imports anywhere in `src/` (and zero mentions in production code)
    const retiredModuleName = `${'liquid'}${'GlassLens'}`;
    const retiredImportPattern = new RegExp(`(?:import|from|require)[\\s\\S]{0,80}${retiredModuleName}`);
    expect(fs.existsSync(path.resolve(cwd, 'src/design-system', `${retiredModuleName}.ts`))).toBe(
      false,
    );
    const allSrcFiles = collectSourceFiles(fs, path, path.resolve(cwd, 'src'));
    expect(allSrcFiles.length).toBeGreaterThan(20);
    for (const filePath of allSrcFiles) {
      const content = fs.readFileSync(filePath, 'utf8');
      expect(content, `Unexpected retired lens import in ${filePath}`).not.toMatch(
        retiredImportPattern,
      );
      if (!filePath.includes('__tests__')) {
        expect(content, `Unexpected retired lens reference in ${filePath}`).not.toContain(
          retiredModuleName,
        );
        if (filePath.endsWith('.tsx')) {
          expect(content, `Forbidden native <select> in ${filePath}; use CustomSelect`).not.toMatch(
            /<select\b/,
          );
          expect(content, `Forbidden transition-all in ${filePath}`).not.toMatch(
            /\btransition-all\b/,
          );
          expect(
            content,
            `Forbidden raw Tailwind backdrop-blur-* in ${filePath}; use .win-acrylic / .win-acrylic-dark`,
          ).not.toMatch(/\bbackdrop-blur-/);
        }
      }
    }
  });
});
