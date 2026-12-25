import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import {
  GeneralSettingsPane,
  SyncSettingsPane,
} from '../features/settings/SettingsPanesFoundation';
import { useCoordinatorStore, useSyncAIStore } from '../stores';
import { LEGACY_PRIMARY_BACKEND_ID, type DriveSyncConfig } from '../types/domain';

describe('Windows Silent Background Autostart & Sync Backend Deletion', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    mock = new InMemoryMockTransport(false);
    setTransport(mock);
    useCoordinatorStore.setState({
      autostartSilent: true,
      appPreferencesLoaded: false,
      toasts: [],
    });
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

  it('exposes 开机后台静默启动 under 系统集成, defaults ON, disables when autostart is OFF, and persists preference', async () => {
    render(<GeneralSettingsPane />);

    const autostartSwitch = screen.getByRole('switch', { name: '开机自动启动 Charkle' });
    const silentSwitch = screen.getByRole('switch', { name: '开机后台静默启动' });

    // Autostart starts OFF -> silent switch defaults checked but disabled until autostart is enabled
    expect(autostartSwitch).toHaveAttribute('aria-checked', 'false');
    expect(silentSwitch).toHaveAttribute('aria-checked', 'true');
    expect(silentSwitch).toBeDisabled();

    // Enable autostart -> silent switch unlocks and remains ON
    fireEvent.click(autostartSwitch);
    await waitFor(() => {
      expect(autostartSwitch).toHaveAttribute('aria-checked', 'true');
      expect(silentSwitch).not.toBeDisabled();
    });
    expect(useCoordinatorStore.getState().toasts.at(-1)?.message).toContain('后台静默运行');

    // Toggle silent startup OFF -> persists to AppPreferences
    fireEvent.click(silentSwitch);
    await waitFor(() => {
      expect(silentSwitch).toHaveAttribute('aria-checked', 'false');
      expect(mock.mockAppPreferences.autostartSilent).toBe(false);
    });

    // Toggle silent startup back ON -> persists to AppPreferences
    fireEvent.click(silentSwitch);
    await waitFor(() => {
      expect(silentSwitch).toHaveAttribute('aria-checked', 'true');
      expect(mock.mockAppPreferences.autostartSilent).toBe(true);
    });
  });

  it('allows deleting the single paused Google Drive sync backend via row delete button with confirmation and reverts to local-only mode', async () => {
    const singleGoogleCfg: DriveSyncConfig = {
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
      localLibraryPath: 'D:\\CharkleLocal',
      autoSyncIntervalSeconds: 120,
      syncThumbnails: true,
      syncEmbeddings: true,
      backends: [
        {
          id: LEGACY_PRIMARY_BACKEND_ID,
          name: 'Google Drive',
          mode: 'directAPIWithGDirect',
          isEnabled: false,
          isPrimary: true,
          rootFolderName: 'Charkle',
          sharedFolderURLOrID: '',
          mountPath: 'G:\\',
          selectedGDirectAccount: null,
          useGDirectIPAcceleration: true,
          iCloudFolderName: 'Charkle',
          iCloudCustomFolderPath: '',
          iCloudContainerIdentifier: '',
          webDAVServerURL: '',
          webDAVUsername: '',
          webDAVRemotePath: '/Charkle',
          localLibraryPath: 'D:\\CharkleLocal',
        },
      ],
    };
    await mock.saveSyncConfig(singleGoogleCfg);
    await useSyncAIStore.getState().refreshSyncAndCache();
    useSyncAIStore.setState((s) => ({
      syncStatus: s.syncStatus
        ? {
            ...s.syncStatus,
            lastError: 'HTTP error (400): { "error": "invalid_grant", "error_description": "Bad Request" }',
            backendStatuses: (s.syncStatus.backendStatuses ?? []).map((b) => ({
              ...b,
              lastError: 'HTTP error (400): { "error": "invalid_grant", "error_description": "Bad Request" }',
            })),
          }
        : null,
    }));

    render(<SyncSettingsPane />);

    expect(screen.getAllByTestId('sync-backend-row')).toHaveLength(1);
    const deleteBtn = screen.getByRole('button', { name: '删除 Google Drive' });
    expect(deleteBtn).toBeInTheDocument();

    // Open confirmation modal -> cancel preserves backend
    fireEvent.click(deleteBtn);
    expect(await screen.findByTestId('delete-sync-backend-modal')).toBeInTheDocument();
    expect(screen.getByText(/最后一个云同步后端/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: '取消' }));
    await waitFor(() => {
      expect(screen.queryByTestId('delete-sync-backend-modal')).not.toBeInTheDocument();
    });
    expect(useSyncAIStore.getState().syncConfig?.mode).toBe('directAPIWithGDirect');

    // Open confirmation modal again -> confirm deletes and returns to local-only mode
    fireEvent.click(deleteBtn);
    expect(await screen.findByTestId('delete-sync-backend-modal')).toBeInTheDocument();
    fireEvent.click(screen.getByTestId('confirm-delete-sync-backend-btn'));

    await waitFor(() => {
      expect(useSyncAIStore.getState().syncConfig?.mode).toBe('localOnly');
      expect(screen.getByText('当前素材库仅保存在本机')).toBeInTheDocument();
    });
    expect(useSyncAIStore.getState().syncStatus?.lastError ?? null).toBeNull();
    expect(useCoordinatorStore.getState().toasts.at(-1)?.message).toContain('已切回纯本地模式');
  });

  it('exposes delete action inside the edit modal for an existing sync backend and promotes remaining backend in multi-backend mode', async () => {
    const webdavId = '22222222-3333-4444-5555-666666666666';
    const multiCfg: DriveSyncConfig = {
      mode: 'directAPIWithGDirect',
      rootFolderName: 'Studio',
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
      backends: [
        {
          id: LEGACY_PRIMARY_BACKEND_ID,
          name: 'Google Drive',
          mode: 'directAPIWithGDirect',
          isEnabled: true,
          isPrimary: true,
          rootFolderName: 'Studio',
          sharedFolderURLOrID: '',
          mountPath: 'G:\\',
          selectedGDirectAccount: null,
          useGDirectIPAcceleration: true,
          iCloudFolderName: 'Charkle',
          iCloudCustomFolderPath: '',
          iCloudContainerIdentifier: '',
          webDAVServerURL: '',
          webDAVUsername: '',
          webDAVRemotePath: '/Charkle',
          localLibraryPath: '',
        },
        {
          id: webdavId,
          name: '坚果云备份',
          mode: 'webDAV',
          isEnabled: true,
          isPrimary: false,
          rootFolderName: 'Charkle',
          sharedFolderURLOrID: '',
          mountPath: 'G:\\',
          selectedGDirectAccount: null,
          useGDirectIPAcceleration: true,
          iCloudFolderName: 'Charkle',
          iCloudCustomFolderPath: '',
          iCloudContainerIdentifier: '',
          webDAVServerURL: 'https://dav.jianguoyun.com/dav/',
          webDAVUsername: 'designer@example.com',
          webDAVRemotePath: '/Charkle',
          localLibraryPath: '',
        },
      ],
    };
    await mock.saveSyncConfig(multiCfg);
    await useSyncAIStore.getState().refreshSyncAndCache();

    render(<SyncSettingsPane />);
    expect(screen.getAllByTestId('sync-backend-row')).toHaveLength(2);

    // Click 编辑 on the first row (Google Drive) -> delete via modal footer button
    const editButtons = screen.getAllByRole('button', { name: '编辑' });
    fireEvent.click(editButtons[0]);
    const modalDeleteBtn = await screen.findByTestId('modal-delete-sync-backend-btn');
    fireEvent.click(modalDeleteBtn);

    expect(await screen.findByTestId('delete-sync-backend-modal')).toBeInTheDocument();
    expect(screen.getByText(/将自动由剩余后端接管主后端/)).toBeInTheDocument();
    await act(async () => {
      fireEvent.click(screen.getByTestId('confirm-delete-sync-backend-btn'));
    });

    await waitFor(() => {
      expect(screen.getAllByTestId('sync-backend-row')).toHaveLength(1);
      expect(useSyncAIStore.getState().syncConfig?.mode).toBe('webDAV');
    });
    expect(screen.getByText('坚果云备份')).toBeInTheDocument();
    expect(screen.getByText('主后端')).toBeInTheDocument();
  });

  it('exposes 删除此同步后端 inside the overflow (...) menu even when only a single backend is configured', async () => {
    const singleWebdavCfg: DriveSyncConfig = {
      mode: 'webDAV',
      rootFolderName: 'Charkle',
      sharedFolderURLOrID: '',
      mountPath: 'G:\\',
      selectedGDirectAccount: null,
      useGDirectIPAcceleration: true,
      iCloudFolderName: 'Charkle',
      iCloudCustomFolderPath: '',
      webDAVServerURL: 'https://dav.jianguoyun.com/dav/',
      webDAVUsername: 'designer@example.com',
      webDAVRemotePath: '/Charkle',
      localLibraryPath: '',
      autoSyncIntervalSeconds: 120,
      syncThumbnails: true,
      syncEmbeddings: true,
      backends: [],
    };
    await mock.saveSyncConfig(singleWebdavCfg);
    await useSyncAIStore.getState().refreshSyncAndCache();

    render(<SyncSettingsPane />);
    expect(screen.getAllByTestId('sync-backend-row')).toHaveLength(1);

    fireEvent.click(screen.getByRole('button', { name: '更多操作 WebDAV 云盘' }));
    const menuDelete = await screen.findByText('删除此同步后端');
    fireEvent.click(menuDelete);

    expect(await screen.findByTestId('delete-sync-backend-modal')).toBeInTheDocument();
    fireEvent.click(screen.getByTestId('confirm-delete-sync-backend-btn'));

    await waitFor(() => {
      expect(useSyncAIStore.getState().syncConfig?.mode).toBe('localOnly');
      expect(screen.getByText('当前素材库仅保存在本机')).toBeInTheDocument();
    });
  });
});
