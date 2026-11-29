import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import {
  LibrarySettingsPane,
  StorageLocationWizardModal,
  SyncSettingsPane,
} from '../features/settings/SettingsPanesFoundation';
import { useCoordinatorStore, useSyncAIStore } from '../stores';
import {
  LEGACY_PRIMARY_BACKEND_ID,
  isDirectGoogleDriveAccount,
  type DriveSyncConfig,
} from '../types/domain';

describe('Charkle v1.4.0 Multi-Backend Sync & iCloud Drive UI', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    mock = new InMemoryMockTransport(false);
    setTransport(mock);
    useCoordinatorStore.setState({ toasts: [] });
    useSyncAIStore.setState({
      syncConfig: null,
      syncStatus: null,
      iCloudAvailability: {
        isUbiquityContainerAvailable: false,
        ubiquityDocumentsPath: null,
        systemCloudDocsPath: '%USERPROFILE%\\iCloudDrive',
        defaultDisplayLocation: 'iCloud Drive / Charkle',
      },
      lastSyncReport: null,
      lastMigrationReport: null,
      diagnostics: null,
      syncing: false,
      syncingBackendId: null,
      migrating: false,
      testingWebdav: false,
      testingBackend: false,
      signingInGoogle: false,
      hasGoogleOAuthClient: false,
      hasWebdavPassword: false,
      statusMessage: null,
      errorMessage: null,
    });
  });

  it('never classifies an iCloud Drive account as a Google Drive Direct API account', () => {
    expect(
      isDirectGoogleDriveAccount({
        email: 'iCloud Drive / Charkle',
        displayName: 'iCloud Drive',
        source: 'iCloud Drive',
      }),
    ).toBe(false);
  });

  it('allows enabling iCloud Drive directly from local-only onboarding and shows iCloud status card', async () => {
    const localCfg: DriveSyncConfig = {
      mode: 'localOnly',
      rootFolderName: 'Charkle',
      sharedFolderURLOrID: '',
      mountPath: 'G:\\',
      selectedGDirectAccount: null,
      useGDirectIPAcceleration: true,
      iCloudFolderName: 'Charkle',
      iCloudCustomFolderPath: '',
      webDAVServerURL: '',
      webDAVUsername: '',
      webDAVRemotePath: '/Charkle',
      localLibraryPath: 'D:\\CharkleLocal',
      autoSyncIntervalSeconds: 120,
      syncThumbnails: true,
      syncEmbeddings: true,
      backends: [],
    };
    await mock.saveSyncConfig(localCfg);
    await useSyncAIStore.getState().refreshSyncAndCache();

    render(<SyncSettingsPane />);

    expect(screen.getByText('iCloud Drive 云同步')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: '启用 iCloud Drive' }));

    await waitFor(() => {
      expect(useSyncAIStore.getState().syncConfig?.mode).toBe('iCloudDrive');
    });

    expect(await screen.findByTestId('sync-backends-section')).toBeInTheDocument();
    expect(screen.getByTestId('sync-icloud-status-section')).toBeInTheDocument();
    expect(screen.getByText(/%USERPROFILE%\\iCloudDrive/)).toBeInTheDocument();
  });

  it('supports simultaneous multi-backend management (add secondary iCloud, toggle, set primary, remove) and multi-backend Library headline', async () => {
    const googleCfg: DriveSyncConfig = {
      mode: 'directAPIWithGDirect',
      rootFolderName: 'StudioLib',
      sharedFolderURLOrID: '',
      mountPath: 'G:\\',
      selectedGDirectAccount: null,
      useGDirectIPAcceleration: true,
      iCloudFolderName: 'Charkle',
      iCloudCustomFolderPath: '',
      webDAVServerURL: '',
      webDAVUsername: '',
      webDAVRemotePath: '/Charkle',
      localLibraryPath: '',
      autoSyncIntervalSeconds: 120,
      syncThumbnails: true,
      syncEmbeddings: true,
      backends: [],
    };
    await mock.saveSyncConfig(googleCfg);
    await useSyncAIStore.getState().refreshSyncAndCache();

    const { rerender } = render(<SyncSettingsPane />);

    // Initially 1 primary backend row
    expect(screen.getAllByTestId('sync-backend-row')).toHaveLength(1);

    // Add a secondary iCloud Drive backend via store action (same path as BackendProfileEditorModal)
    let ok = false;
    await act(async () => {
      ok = await useSyncAIStore.getState().upsertBackend({
        id: '11111111-2222-3333-4444-555555555555',
        name: 'iCloud 同步镜像',
        mode: 'iCloudDrive',
        isEnabled: true,
        isPrimary: false,
        rootFolderName: 'Charkle',
        sharedFolderURLOrID: '',
        mountPath: 'G:\\',
        selectedGDirectAccount: null,
        useGDirectIPAcceleration: true,
        iCloudFolderName: 'CharkleMirror',
        iCloudCustomFolderPath: '',
        iCloudContainerIdentifier: '',
        webDAVServerURL: '',
        webDAVUsername: '',
        webDAVRemotePath: '/Charkle',
        localLibraryPath: '',
      });
    });
    expect(ok).toBe(true);

    await waitFor(() => {
      expect(screen.getAllByTestId('sync-backend-row')).toHaveLength(2);
    });
    expect(screen.getByText('iCloud 同步镜像')).toBeInTheDocument();
    expect(screen.getByText('并行镜像')).toBeInTheDocument();
    expect(screen.getByTestId('sync-icloud-status-section')).toBeInTheDocument();

    // Library pane displays multi-backend headline
    rerender(<LibrarySettingsPane />);
    expect(screen.getByText('多后端同时同步（2 个）')).toBeInTheDocument();

    // Promote secondary iCloud backend to primary
    let promoted = false;
    await act(async () => {
      promoted = await useSyncAIStore
        .getState()
        .setPrimaryBackend('11111111-2222-3333-4444-555555555555');
    });
    expect(promoted).toBe(true);
    expect(useSyncAIStore.getState().syncConfig?.mode).toBe('iCloudDrive');

    // Remove the old Google backend -> leaves 1 active primary iCloud backend
    let removed = false;
    await act(async () => {
      removed = await useSyncAIStore.getState().removeBackend(LEGACY_PRIMARY_BACKEND_ID);
    });
    expect(removed).toBe(true);
    expect(useSyncAIStore.getState().syncConfig?.backends).toHaveLength(1);
  });

  it('includes iCloud Drive option inside StorageLocationWizardModal and migrates cleanly', async () => {
    const localCfg: DriveSyncConfig = {
      mode: 'localOnly',
      rootFolderName: 'Charkle',
      sharedFolderURLOrID: '',
      mountPath: 'G:\\',
      selectedGDirectAccount: null,
      useGDirectIPAcceleration: true,
      iCloudFolderName: 'Charkle',
      iCloudCustomFolderPath: '',
      webDAVServerURL: '',
      webDAVUsername: '',
      webDAVRemotePath: '/Charkle',
      localLibraryPath: 'D:\\LocalLib',
      autoSyncIntervalSeconds: 120,
      syncThumbnails: true,
      syncEmbeddings: true,
      backends: [],
    };
    await mock.saveSyncConfig(localCfg);
    await useSyncAIStore.getState().refreshSyncAndCache();

    let closed = false;
    render(<StorageLocationWizardModal open onClose={() => { closed = true; }} />);

    const icloudBtn = screen.getByRole('radio', { name: 'iCloud Drive' });
    fireEvent.click(icloudBtn);

    const folderInput = screen.getByPlaceholderText('Charkle');
    fireEvent.change(folderInput, { target: { value: 'StudioICloud' } });

    fireEvent.click(screen.getByRole('button', { name: '开始无损迁移' }));

    await waitFor(() => {
      expect(closed).toBe(true);
      expect(useSyncAIStore.getState().syncConfig?.mode).toBe('iCloudDrive');
      expect(useSyncAIStore.getState().lastMigrationReport?.targetMode).toBe('iCloudDrive');
    });
  });

  it('surfaces partial multi-backend sync failure warning instead of success toast', async () => {
    const origSyncNow = mock.syncNow.bind(mock);
    mock.syncNow = async () => {
      const base = await origSyncNow();
      return {
        ...base,
        uploadedOps: 2,
        downloadedOps: 1,
        isPartialSuccess: true,
        failedBackendNames: ['WebDAV 备份'],
      };
    };

    const report = await useSyncAIStore.getState().syncNow();
    expect(report?.isPartialSuccess).toBe(true);
    expect(useSyncAIStore.getState().errorMessage).toContain('WebDAV 备份');
    const toasts = useCoordinatorStore.getState().toasts;
    expect(toasts.at(-1)?.tone).toBe('error');
    expect(toasts.at(-1)?.message).toContain('WebDAV 备份');
  });

  it('renders Fluent 2 auto-sync interval picker (no native select) and enforces quiet background sync rules', async () => {
    const { foregroundSyncCooldownMs } = await import('../types/domain');

    expect(foregroundSyncCooldownMs(0)).toBeNull();
    expect(foregroundSyncCooldownMs(120)).toBe(120_000);
    expect(foregroundSyncCooldownMs(300)).toBe(180_000);
    expect(foregroundSyncCooldownMs(600)).toBe(300_000);
    expect(foregroundSyncCooldownMs(1800)).toBe(600_000);

    const driveCfg: DriveSyncConfig = {
      mode: 'directAPIWithGDirect',
      rootFolderName: 'Charkle',
      sharedFolderURLOrID: '',
      mountPath: 'G:\\',
      selectedGDirectAccount: null,
      useGDirectIPAcceleration: true,
      iCloudFolderName: 'Charkle',
      iCloudCustomFolderPath: '',
      webDAVServerURL: '',
      webDAVUsername: '',
      webDAVRemotePath: '/Charkle',
      localLibraryPath: '',
      autoSyncIntervalSeconds: 120,
      syncThumbnails: true,
      syncEmbeddings: true,
      backends: [],
    };
    await mock.saveSyncConfig(driveCfg);
    await useSyncAIStore.getState().refreshSyncAndCache();

    const { container } = render(<SyncSettingsPane />);

    expect(container.querySelectorAll('select')).toHaveLength(0);
    const intervalTrigger = screen.getByRole('combobox', { name: '自动同步间隔' });
    expect(intervalTrigger).toHaveTextContent('每 2 分钟');

    // Manual-only interval (0) skips quiet sync cleanly without invoking transport.
    let quietCalls = 0;
    mock.syncQuietlyIfReady = async () => {
      quietCalls += 1;
      throw new Error('simulated transient offline');
    };

    const currentCfg = useSyncAIStore.getState().syncConfig!;
    await act(async () => {
      await useSyncAIStore
        .getState()
        .saveSyncConfig({ ...currentCfg, autoSyncIntervalSeconds: 0 }, undefined, { quiet: true });
    });
    const skipped = await useSyncAIStore.getState().syncQuietlyIfReady(true);
    expect(skipped).toBeNull();
    expect(quietCalls).toBe(0);

    // Re-enable auto-sync -> transient network errors stay completely silent (no red error / toast).
    await act(async () => {
      await useSyncAIStore
        .getState()
        .saveSyncConfig({ ...currentCfg, autoSyncIntervalSeconds: 300 }, undefined, { quiet: true });
    });
    useCoordinatorStore.setState({ toasts: [] });
    const quietFailed = await useSyncAIStore.getState().syncQuietlyIfReady(true);
    expect(quietFailed).toBeNull();
    expect(quietCalls).toBe(1);
    expect(useSyncAIStore.getState().errorMessage).toBeNull();
    expect(useCoordinatorStore.getState().toasts).toHaveLength(0);
  });
});
