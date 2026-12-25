import React, { useEffect, useRef, useState } from 'react';
import {
  Add16Regular,
  ArrowCircleUp16Regular,
  ArrowSwap16Regular,
  ArrowSync16Regular,
  BookOpen16Regular,
  CheckmarkCircle16Filled,
  Clock16Regular,
  Cloud16Regular,
  Color20Regular,
  Delete16Regular,
  Desktop16Regular,
  DocumentCode16Regular,
  Edit16Regular,
  FolderOpen16Regular,
  Info16Regular,
  Key16Regular,
  MoreHorizontal16Regular,
  Open16Regular,
  PersonAvailable16Regular,
  PersonCircle16Regular,
  Sparkle16Regular,
  Star16Regular,
  VideoClip16Regular,
  WeatherMoon16Regular,
  WeatherSunny16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import { runMaterialPackageImport } from '../import/materialPackageImport';
import {
  CharkleSlider,
  CustomSelect,
  DropdownMenu,
  MenuItem,
  MenuSeparator,
  SegmentedControl,
  Switch,
  useResolvedIsDark,
  type ThemeMode,
} from '../../design-system';
import { useCoordinatorStore, useLibraryStore, useSyncAIStore } from '../../stores';
import {
  AUTO_SYNC_INTERVAL_OPTIONS,
  QUICKLOOK_ASSET_FORMAT_META,
  backendLocationSummary,
  backendModeLabel,
  createDefaultBackendProfile,
  enabledBackends,
  formatVideoDurationText,
  isDirectGoogleDriveAccount,
  resolveBackends,
  synchronizePrimaryFields,
  type DriveSyncConfig,
  type DriveTransportMode,
  type GalleryLayoutMode,
  type LocalImportMode,
  type QuickLookFormatModeSetting,
  type QuickLookPreviewMode,
  type RenameFileWithTitleMode,
  type StorageMigrationReport,
  type SyncBackendProfile,
  type SyncBackendStatus,
  type SyncStatus,
  type VideoDownloadStoragePolicy,
} from '../../types/domain';
import {
  activeStorageLocationSummary,
  formatBytes,
  GDIRECT_TUTORIAL_URL,
  InlineGuideDisclosure,
  isValidHttpUrl,
  relativeTimeText,
  resolveSharedFolderID,
  SettingsButton,
  SettingsCardDivider,
  SettingsGuideStep,
  SettingsInput,
  SettingsRow,
  SettingsSection,
  SettingsStatusBadge,
  SettingsSubModal,
  SettingsSwitch,
  storageModeHeadline,
} from './SettingsChrome';

const DEFAULT_SYNC_CONFIG: DriveSyncConfig = {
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
  localLibraryPath: '',
  autoSyncIntervalSeconds: 120,
  syncThumbnails: true,
  syncEmbeddings: true,
  backends: [],
};

function isSyncPhaseBusy(status: SyncStatus | null): boolean {
  if (!status) return false;
  if (typeof status.phase === 'string') {
    return status.phase === 'scanning' || status.phase === 'merging';
  }
  return 'uploading' in status.phase || 'downloading' in status.phase;
}

function localizedSyncPhaseTitle(status: SyncStatus | null): string {
  if (!status) return '同步中…';
  const p = status.phase;
  if (typeof p === 'string') {
    if (p === 'scanning') return '正在扫描目录变更…';
    if (p === 'merging') return '正在合并增量索引…';
    return '同步中…';
  }
  if ('uploading' in p) {
    return `正在上传素材（${p.uploading.completed}/${p.uploading.total}）…`;
  }
  if ('downloading' in p) {
    return `正在下载云端素材（${p.downloading.completed}/${p.downloading.total}）…`;
  }
  return '上次同步遇到异常';
}

function syncIdleHeadline(status: SyncStatus | null): string {
  if (!status) return '等待首次同步';
  if (typeof status.phase === 'object' && 'error' in status.phase) {
    return '上次同步遇到异常';
  }
  if (status.pendingOpCount > 0) {
    return `有 ${status.pendingOpCount} 项本地变更待同步`;
  }
  return status.lastSyncedAt ? '已与云端保持同步' : '等待首次同步';
}

function syncIndicatorColor(status: SyncStatus | null): string {
  if (!status) return 'var(--text-tertiary)';
  if (typeof status.phase === 'object' && 'error' in status.phase) {
    return 'var(--settings-destructive)';
  }
  if (isSyncPhaseBusy(status) || status.pendingOpCount > 0) {
    return 'var(--settings-warning)';
  }
  return status.lastSyncedAt ? 'var(--settings-positive)' : 'var(--text-tertiary)';
}

// =========================================================================
// Shared Sheet 1: Google OAuth Credential Setup (mirrors GoogleOAuthSetupSheet.swift)
// =========================================================================

export const GoogleOAuthSetupModal: React.FC<{
  open: boolean;
  onClose: () => void;
  autoSignInAfterSave?: boolean;
  onCompleted?: () => void;
}> = ({ open, onClose, autoSignInAfterSave = true, onCompleted }) => {
  const saveGoogleOAuthClient = useSyncAIStore((s) => s.saveGoogleOAuthClient);
  const importGoogleOAuthSecretFile = useSyncAIStore((s) => s.importGoogleOAuthSecretFile);
  const signInGoogleDrive = useSyncAIStore((s) => s.signInGoogleDrive);
  const signingInGoogle = useSyncAIStore((s) => s.signingInGoogle);

  const [clientId, setClientId] = useState('');
  const [clientSecret, setClientSecret] = useState('');
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    setClientId('');
    setClientSecret('');
  }, [open]);

  const busy = saving || signingInGoogle;

  const handleImportJson = async () => {
    setSaving(true);
    try {
      const ok = await importGoogleOAuthSecretFile();
      if (ok) {
        onClose();
        onCompleted?.();
        if (autoSignInAfterSave) {
          void signInGoogleDrive();
        }
      }
    } finally {
      setSaving(false);
    }
  };

  const handleManualSave = async () => {
    const cid = clientId.trim();
    if (!cid) return;
    setSaving(true);
    try {
      const ok = await saveGoogleOAuthClient(cid, clientSecret.trim());
      if (ok) {
        onClose();
        onCompleted?.();
        if (autoSignInAfterSave) {
          void signInGoogleDrive();
        }
      }
    } finally {
      setSaving(false);
    }
  };

  return (
    <SettingsSubModal
      open={open}
      onClose={onClose}
      title={
        <span className="inline-flex items-center gap-2">
          <Key16Regular className="w-4 h-4 shrink-0" />
          <span>配置 Google Drive 登录凭据</span>
        </span>
      }
      subtitle="Charkle 直连你自己的 Google Drive，仅首次需要配置一次桌面端凭据，密钥安全保存于 Windows 凭据管理器。"
      width="md"
      footer={
        <>
          <SettingsButton variant="standard" disabled={busy} onClick={onClose}>
            取消
          </SettingsButton>
          <SettingsButton
            variant="accent"
            loading={busy}
            disabled={!clientId.trim()}
            onClick={() => void handleManualSave()}
          >
            {autoSignInAfterSave ? '保存并前往 Google 登录' : '保存凭据'}
          </SettingsButton>
        </>
      }
    >
      <div className="rounded-[var(--win-radius-card)] bg-[var(--settings-subtle)] border border-[var(--win-stroke-card)] p-3 flex flex-col gap-2.5">
        <button
          type="button"
          onClick={() => void getTransport().openExternalUrl(GDIRECT_TUTORIAL_URL)}
          className="inline-flex items-center gap-1.5 text-[12px] font-medium text-[var(--accent)] hover:underline cursor-pointer self-start focus-visible:outline-2 focus-visible:outline-[var(--accent)] rounded-[var(--win-radius-control)]"
        >
          <BookOpen16Regular className="w-3.5 h-3.5 shrink-0" />
          <span>查看 Google Cloud 桌面端凭据 3 分钟图文教程</span>
          <Open16Regular className="w-3 h-3 shrink-0" />
        </button>

        <div className="flex flex-wrap items-center gap-2">
          <SettingsButton
            variant="standard"
            loading={busy}
            onClick={() => void handleImportJson()}
          >
            <DocumentCode16Regular className="w-3.5 h-3.5 shrink-0" />
            导入 client_secret.json…
          </SettingsButton>
        </div>
      </div>

      <div className="flex flex-col gap-2.5">
        <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
          或手动粘贴创建的桌面端凭据
        </span>

        <label className="flex flex-col gap-1">
          <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">Client ID</span>
          <SettingsInput
            type="text"
            value={clientId}
            onChange={(e) => setClientId(e.target.value)}
            placeholder="例如：1234567890-xxxx.apps.googleusercontent.com"
          />
        </label>

        <label className="flex flex-col gap-1">
          <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
            Client Secret
          </span>
          <SettingsInput
            type="password"
            value={clientSecret}
            onChange={(e) => setClientSecret(e.target.value)}
            placeholder="例如：GOCSPX-xxxxxxxx"
          />
        </label>
      </div>
    </SettingsSubModal>
  );
};

// =========================================================================
// Shared Sheet 2: WebDAV Editor Modal (mirrors SyncSettingsPane.webDAVEditorSheet)
// =========================================================================

export const WebDAVEditorModal: React.FC<{
  open: boolean;
  onClose: () => void;
  initialConfig: DriveSyncConfig;
  onSaved?: () => void;
}> = ({ open, onClose, initialConfig, onSaved }) => {
  const hasWebdavPassword = useSyncAIStore((s) => s.hasWebdavPassword);
  const testingWebdav = useSyncAIStore((s) => s.testingWebdav);
  const testWebdavConnection = useSyncAIStore((s) => s.testWebdavConnection);
  const saveSyncConfig = useSyncAIStore((s) => s.saveSyncConfig);

  const [url, setUrl] = useState(initialConfig.webDAVServerURL);
  const [username, setUsername] = useState(initialConfig.webDAVUsername);
  const [remotePath, setRemotePath] = useState(initialConfig.webDAVRemotePath || '/Charkle');
  const [password, setPassword] = useState('');
  const [saving, setSaving] = useState(false);
  const [inlineMsg, setInlineMsg] = useState<{ ok: boolean; text: string } | null>(null);
  const wasOpenRef = useRef(false);

  useEffect(() => {
    if (open && !wasOpenRef.current) {
      setUrl(initialConfig.webDAVServerURL);
      setUsername(initialConfig.webDAVUsername);
      setRemotePath(initialConfig.webDAVRemotePath || '/Charkle');
      setPassword('');
      setInlineMsg(null);
    } else if (!open) {
      setPassword('');
    }
    wasOpenRef.current = open;
  }, [open, initialConfig]);

  const trimmedUrl = url.trim();
  const isUrlValid = isValidHttpUrl(trimmedUrl);
  const showUrlError = trimmedUrl.length > 0 && !isUrlValid;
  const buildDraft = (): DriveSyncConfig => ({
    ...initialConfig,
    mode: 'webDAV',
    webDAVServerURL: trimmedUrl,
    webDAVUsername: username.trim(),
    webDAVRemotePath: remotePath.trim() || '/Charkle',
  });

  const handleTest = async () => {
    if (!isUrlValid) {
      setInlineMsg({ ok: false, text: '请输入以 https:// 或 http:// 开头的有效 WebDAV 服务器地址' });
      return;
    }
    const res = await testWebdavConnection(buildDraft(), password || null);
    setInlineMsg({ ok: res.ok, text: res.message });
    if (res.ok) setPassword('');
  };

  const handleSave = async () => {
    if (!isUrlValid) {
      setInlineMsg({ ok: false, text: '请输入以 https:// 或 http:// 开头的有效 WebDAV 服务器地址' });
      return;
    }
    setSaving(true);
    try {
      const ok = await saveSyncConfig(buildDraft(), password || undefined);
      if (ok) {
        setPassword('');
        onSaved?.();
        onClose();
      }
    } finally {
      setSaving(false);
    }
  };

  return (
    <SettingsSubModal
      open={open}
      onClose={onClose}
      title="配置 WebDAV 云盘"
      subtitle="兼容坚果云、Nextcloud、群晖 NAS、Alist 等任意标准 WebDAV 服务"
      width="md"
      footer={
        <>
          <SettingsButton variant="standard" disabled={saving || testingWebdav} onClick={onClose}>
            取消
          </SettingsButton>
          <SettingsButton
            variant="standard"
            loading={testingWebdav}
            disabled={!isUrlValid || saving}
            onClick={() => void handleTest()}
          >
            {testingWebdav ? '测试中…' : '测试连接'}
          </SettingsButton>
          <SettingsButton
            variant="accent"
            loading={saving}
            disabled={!isUrlValid || testingWebdav}
            onClick={() => void handleSave()}
          >
            保存配置
          </SettingsButton>
        </>
      }
    >
      <div className="flex flex-col gap-2.5">
        <label className="flex flex-col gap-1">
          <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">服务器地址</span>
          <SettingsInput
            type="text"
            value={url}
            onChange={(e) => setUrl(e.target.value)}
            placeholder="https://dav.jianguoyun.com/dav/"
          />
          {showUrlError && (
            <span className="text-[11px] text-[var(--settings-warning)]">
              请输入以 https:// 或 http:// 开头的有效服务器地址
            </span>
          )}
        </label>

        <label className="flex flex-col gap-1">
          <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
            账号 / 用户名
          </span>
          <SettingsInput
            type="text"
            value={username}
            onChange={(e) => setUsername(e.target.value)}
            placeholder="邮箱或用户名"
          />
        </label>

        <label className="flex flex-col gap-1">
          <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
            应用密码（保存至 Windows 凭据管理器）
          </span>
          <SettingsInput
            type="password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            placeholder={hasWebdavPassword ? '••••••••（留空保持不变）' : '输入密码或应用授权码'}
          />
        </label>

        <label className="flex flex-col gap-1">
          <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
            云端保存路径
          </span>
          <SettingsInput
            type="text"
            value={remotePath}
            onChange={(e) => setRemotePath(e.target.value)}
            placeholder="/Charkle"
          />
        </label>
      </div>

      {inlineMsg && (
        <div
          className={[
            'rounded-[var(--win-radius-control)] px-3 py-2 text-[12px] border',
            inlineMsg.ok
              ? 'bg-[var(--settings-positive)]/10 border-[var(--settings-positive)]/25 text-[var(--text-primary)]'
              : 'bg-[var(--settings-destructive)]/10 border-[var(--settings-destructive)]/25 text-[var(--settings-destructive)]',
          ].join(' ')}
        >
          {inlineMsg.text}
        </div>
      )}
    </SettingsSubModal>
  );
};

// =========================================================================
// Shared Sheet 2.5: Multi-Backend Profile Editor Modal (mirrors BackendEditorSheet)
// =========================================================================

export const BackendProfileEditorModal: React.FC<{
  open: boolean;
  onClose: () => void;
  initialProfile: SyncBackendProfile | null;
  isNew: boolean;
  onRequestDelete?: (profile: SyncBackendProfile) => void;
}> = ({ open, onClose, initialProfile, isNew, onRequestDelete }) => {
  const iCloudAvailability = useSyncAIStore((s) => s.iCloudAvailability);
  const testingBackend = useSyncAIStore((s) => s.testingBackend);
  const testBackendConnection = useSyncAIStore((s) => s.testBackendConnection);
  const upsertBackend = useSyncAIStore((s) => s.upsertBackend);

  const [draft, setDraft] = useState<SyncBackendProfile>(
    initialProfile ?? createDefaultBackendProfile('iCloudDrive'),
  );
  const [webdavPassword, setWebdavPassword] = useState('');
  const [hasSavedPwd, setHasSavedPwd] = useState(false);
  const [saving, setSaving] = useState(false);
  const [inlineMsg, setInlineMsg] = useState<{ ok: boolean; text: string } | null>(null);
  const wasOpenRef = useRef(false);

  useEffect(() => {
    if (open && !wasOpenRef.current && initialProfile) {
      setDraft({ ...initialProfile });
      setWebdavPassword('');
      setInlineMsg(null);
      if (initialProfile.mode === 'webDAV') {
        void getTransport()
          .hasBackendWebdavPassword(initialProfile.id)
          .then(setHasSavedPwd)
          .catch(() => setHasSavedPwd(false));
      } else {
        setHasSavedPwd(false);
      }
    } else if (!open) {
      setWebdavPassword('');
    }
    wasOpenRef.current = open;
  }, [open, initialProfile]);

  const trimmedWebdavUrl = draft.webDAVServerURL.trim();
  const isWebdavValid = isValidHttpUrl(trimmedWebdavUrl);
  const showWebdavError =
    draft.mode === 'webDAV' && trimmedWebdavUrl.length > 0 && !isWebdavValid;

  const canSave =
    draft.mode === 'webDAV'
      ? isWebdavValid
      : draft.mode === 'localOnly'
        ? draft.localLibraryPath.trim().length > 0
        : draft.mode === 'iCloudDrive'
          ? draft.iCloudFolderName.trim().length > 0 ||
            draft.iCloudCustomFolderPath.trim().length > 0
          : draft.rootFolderName.trim().length > 0 || draft.sharedFolderURLOrID.trim().length > 0;

  const buildNormalized = (): SyncBackendProfile => ({
    ...draft,
    name: draft.name.trim() || backendModeLabel(draft.mode),
    rootFolderName: draft.rootFolderName.trim() || 'Charkle',
    sharedFolderURLOrID: draft.sharedFolderURLOrID.trim(),
    iCloudFolderName: draft.iCloudFolderName.trim() || 'Charkle',
    iCloudCustomFolderPath: draft.iCloudCustomFolderPath.trim(),
    webDAVServerURL: trimmedWebdavUrl,
    webDAVUsername: draft.webDAVUsername.trim(),
    webDAVRemotePath: draft.webDAVRemotePath.trim() || '/Charkle',
    localLibraryPath: draft.localLibraryPath.trim(),
  });

  const handleTest = async () => {
    const profile = buildNormalized();
    const res = await testBackendConnection(profile, webdavPassword || null);
    setInlineMsg({ ok: res.ok, text: res.message });
  };

  const handleSave = async () => {
    if (!canSave || saving) return;
    setSaving(true);
    try {
      const ok = await upsertBackend(buildNormalized(), webdavPassword || null);
      if (ok) {
        setWebdavPassword('');
        onClose();
      }
    } finally {
      setSaving(false);
    }
  };

  return (
    <SettingsSubModal
      open={open}
      onClose={onClose}
      title={isNew ? `添加${backendModeLabel(draft.mode)}后端` : `编辑同步后端 · ${draft.name || backendModeLabel(draft.mode)}`}
      subtitle="多个同步后端可同时开启，主后端与并行镜像后端独立维护远端映射，互不覆盖。"
      width="md"
      footer={
        <>
          {!isNew && onRequestDelete && initialProfile && (
            <SettingsButton
              variant="danger"
              disabled={saving || testingBackend}
              data-testid="modal-delete-sync-backend-btn"
              className="mr-auto"
              onClick={() => {
                onClose();
                onRequestDelete(initialProfile);
              }}
            >
              <Delete16Regular className="w-3.5 h-3.5 shrink-0" />
              删除后端
            </SettingsButton>
          )}
          <SettingsButton variant="standard" disabled={saving || testingBackend} onClick={onClose}>
            取消
          </SettingsButton>
          <SettingsButton
            variant="standard"
            loading={testingBackend}
            disabled={!canSave || saving}
            onClick={() => void handleTest()}
          >
            {testingBackend ? '测试中…' : '测试连接'}
          </SettingsButton>
          <SettingsButton
            variant="accent"
            loading={saving}
            disabled={!canSave || testingBackend}
            onClick={() => void handleSave()}
          >
            {isNew ? '添加并保存' : '保存修改'}
          </SettingsButton>
        </>
      }
    >
      <div className="flex flex-col gap-3">
        <label className="flex flex-col gap-1">
          <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">后端显示名称</span>
          <SettingsInput
            type="text"
            value={draft.name}
            onChange={(e) => setDraft({ ...draft, name: e.target.value })}
            placeholder={backendModeLabel(draft.mode)}
          />
        </label>

        <div className="flex items-center justify-between gap-3 rounded-[var(--win-radius-control)] bg-[var(--settings-subtle)] border border-[var(--win-stroke-divider)] px-3 py-2">
          <div className="min-w-0">
            <div className="text-[12px] font-medium text-[var(--text-primary)]">启用此同步后端</div>
            <div className="text-[11px] text-[var(--text-secondary)]">
              关闭后保留配置但不参与自动与手动同步
            </div>
          </div>
          <SettingsSwitch
            checked={draft.isEnabled}
            ariaLabel="启用此同步后端"
            onChange={(isEnabled) => setDraft({ ...draft, isEnabled })}
          />
        </div>

        {draft.mode === 'iCloudDrive' && (
          <div className="flex flex-col gap-2.5">
            <div className="rounded-[var(--win-radius-control)] bg-[var(--settings-subtle)] border border-[var(--win-stroke-divider)] px-3 py-2 text-[11.5px] text-[var(--text-secondary)] flex items-start gap-2">
              <Cloud16Regular className="w-4 h-4 text-[var(--accent)] shrink-0 mt-0.5" />
              <div className="min-w-0">
                {iCloudAvailability?.systemCloudDocsPath ? (
                  <>
                    <div className="font-medium text-[var(--text-primary)]">
                      已检测到本机 Windows 版 iCloud Drive
                    </div>
                    <div className="charkle-mono text-[11px] truncate">
                      {iCloudAvailability.systemCloudDocsPath}
                    </div>
                  </>
                ) : (
                  <div>
                    未自动检测到标准 Windows iCloud Drive 路径；如已安装 Windows 版 iCloud，可点击下方「选择文件夹…」手动指定 iCloud Drive 目录。
                  </div>
                )}
              </div>
            </div>

            <label className="flex flex-col gap-1">
              <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
                iCloud Drive 子目录名称
              </span>
              <SettingsInput
                type="text"
                value={draft.iCloudFolderName}
                onChange={(e) => setDraft({ ...draft, iCloudFolderName: e.target.value })}
                placeholder="Charkle"
              />
            </label>

            <div className="flex flex-col gap-1">
              <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
                自定义 iCloud Drive 文件夹（可选，优先于默认路径）
              </span>
              <div className="flex gap-2">
                <SettingsInput
                  type="text"
                  value={draft.iCloudCustomFolderPath}
                  onChange={(e) => setDraft({ ...draft, iCloudCustomFolderPath: e.target.value })}
                  placeholder="留空自动使用 %USERPROFILE%\\iCloudDrive\\Charkle"
                  className="flex-1"
                />
                <SettingsButton
                  variant="standard"
                  onClick={async () => {
                    const picked = await getTransport().pickDirectoryDialog(
                      '选择 Windows iCloud Drive 同步目录',
                    );
                    if (picked) setDraft({ ...draft, iCloudCustomFolderPath: picked });
                  }}
                >
                  选择文件夹…
                </SettingsButton>
              </div>
            </div>
          </div>
        )}

        {draft.mode === 'directAPIWithGDirect' && (
          <div className="flex flex-col gap-2.5">
            <label className="flex flex-col gap-1">
              <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
                Google Drive 保存路径
              </span>
              <SettingsInput
                type="text"
                value={draft.rootFolderName}
                onChange={(e) => setDraft({ ...draft, rootFolderName: e.target.value })}
                placeholder="Charkle 或 Design/Charkle"
              />
            </label>
            <label className="flex flex-col gap-1">
              <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
                团队共享协作目录链接或 ID（可选）
              </span>
              <SettingsInput
                type="text"
                value={draft.sharedFolderURLOrID}
                onChange={(e) => setDraft({ ...draft, sharedFolderURLOrID: e.target.value })}
                placeholder="https://drive.google.com/drive/folders/…"
              />
            </label>
          </div>
        )}

        {draft.mode === 'webDAV' && (
          <div className="flex flex-col gap-2.5">
            <label className="flex flex-col gap-1">
              <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
                WebDAV 服务器地址
              </span>
              <SettingsInput
                type="text"
                value={draft.webDAVServerURL}
                onChange={(e) => setDraft({ ...draft, webDAVServerURL: e.target.value })}
                placeholder="https://dav.jianguoyun.com/dav/"
              />
              {showWebdavError && (
                <span className="text-[11px] text-[var(--settings-warning)]">
                  请输入以 https:// 或 http:// 开头的有效服务器地址
                </span>
              )}
            </label>
            <div className="grid grid-cols-2 gap-2">
              <label className="flex flex-col gap-1">
                <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
                  账号 / 用户名
                </span>
                <SettingsInput
                  type="text"
                  value={draft.webDAVUsername}
                  onChange={(e) => setDraft({ ...draft, webDAVUsername: e.target.value })}
                  placeholder="邮箱或用户名"
                />
              </label>
              <label className="flex flex-col gap-1">
                <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
                  应用密码
                </span>
                <SettingsInput
                  type="password"
                  value={webdavPassword}
                  onChange={(e) => setWebdavPassword(e.target.value)}
                  placeholder={hasSavedPwd ? '••••••••（留空保持不变）' : '输入专用应用密码'}
                />
              </label>
            </div>
            <label className="flex flex-col gap-1">
              <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
                远端保存路径
              </span>
              <SettingsInput
                type="text"
                value={draft.webDAVRemotePath}
                onChange={(e) => setDraft({ ...draft, webDAVRemotePath: e.target.value })}
                placeholder="/Charkle"
              />
            </label>
          </div>
        )}

        {draft.mode === 'localOnly' && (
          <div className="flex flex-col gap-1">
            <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
              本地镜像文件夹路径
            </span>
            <div className="flex gap-2">
              <SettingsInput
                type="text"
                value={draft.localLibraryPath}
                onChange={(e) => setDraft({ ...draft, localLibraryPath: e.target.value })}
                placeholder="例如：D:\\Backups\\Charkle"
                className="flex-1"
              />
              <SettingsButton
                variant="standard"
                onClick={async () => {
                  const picked = await getTransport().pickDirectoryDialog('选择本地镜像文件夹');
                  if (picked) setDraft({ ...draft, localLibraryPath: picked });
                }}
              >
                选择文件夹…
              </SettingsButton>
            </div>
          </div>
        )}

        {inlineMsg && (
          <div
            data-testid="backend-editor-test-feedback"
            className={[
              'rounded-[var(--win-radius-control)] px-3 py-2 text-[12px] border',
              inlineMsg.ok
                ? 'bg-[var(--settings-positive)]/10 border-[var(--settings-positive)]/25 text-[var(--text-primary)]'
                : 'bg-[var(--settings-destructive)]/10 border-[var(--settings-destructive)]/25 text-[var(--settings-destructive)]',
            ].join(' ')}
          >
            {inlineMsg.text}
          </div>
        )}
      </div>
    </SettingsSubModal>
  );
};

// =========================================================================
// Shared Sheet 3: Unified Storage Location Migration / Switch Wizard
// (mirrors LibrarySettingsPane.storageLocationWizardSheet)
// =========================================================================

type LocationWizardAction = 'migrate' | 'switchOnly';

export const StorageLocationWizardModal: React.FC<{
  open: boolean;
  onClose: () => void;
  initialMode?: DriveTransportMode;
  onMigrated?: (report: StorageMigrationReport) => void;
}> = ({ open, onClose, initialMode, onMigrated }) => {
  const setSettingsTab = useCoordinatorStore((s) => s.setSettingsTab);
  const syncConfig = useSyncAIStore((s) => s.syncConfig);
  const syncStatus = useSyncAIStore((s) => s.syncStatus);
  const iCloudAvailability = useSyncAIStore((s) => s.iCloudAvailability);
  const diagnostics = useSyncAIStore((s) => s.diagnostics);
  const hasWebdavPassword = useSyncAIStore((s) => s.hasWebdavPassword);
  const migrating = useSyncAIStore((s) => s.migrating);
  const runStorageMigration = useSyncAIStore((s) => s.runStorageMigration);
  const saveSyncConfig = useSyncAIStore((s) => s.saveSyncConfig);

  const [action, setAction] = useState<LocationWizardAction>('migrate');
  const [draft, setDraft] = useState<DriveSyncConfig>(syncConfig ?? DEFAULT_SYNC_CONFIG);
  const [webdavPassword, setWebdavPassword] = useState('');
  const [savingSwitch, setSavingSwitch] = useState(false);
  const wasOpenRef = useRef(false);

  useEffect(() => {
    if (open && !wasOpenRef.current) {
      const base = syncConfig ?? DEFAULT_SYNC_CONFIG;
      const mode: DriveTransportMode =
        initialMode ?? (base.mode === 'gdirectMount' ? 'directAPIWithGDirect' : base.mode);
      setDraft({
        ...base,
        mode,
        iCloudFolderName: base.iCloudFolderName || 'Charkle',
        iCloudCustomFolderPath: base.iCloudCustomFolderPath || '',
      });
      setAction('migrate');
      setWebdavPassword('');
    } else if (!open) {
      setWebdavPassword('');
    }
    wasOpenRef.current = open;
  }, [open, syncConfig, initialMode]);

  const targetMode: DriveTransportMode =
    draft.mode === 'gdirectMount' ? 'directAPIWithGDirect' : draft.mode;

  const hasReadyGoogleAccount =
    isDirectGoogleDriveAccount(syncStatus?.account) ||
    Boolean(diagnostics?.gdirect.defaultAccount) ||
    (diagnostics?.gdirect.accounts.length ?? 0) > 0;

  const trimmedWebdavUrl = draft.webDAVServerURL.trim();
  const isWebdavUrlValid = isValidHttpUrl(trimmedWebdavUrl);
  const showWebdavUrlError =
    targetMode === 'webDAV' && trimmedWebdavUrl.length > 0 && !isWebdavUrlValid;

  const canConfirm =
    targetMode === 'localOnly'
      ? draft.localLibraryPath.trim().length > 0
      : targetMode === 'webDAV'
        ? isWebdavUrlValid
        : targetMode === 'iCloudDrive'
          ? (draft.iCloudFolderName?.trim().length ?? 0) > 0 ||
            (draft.iCloudCustomFolderPath?.trim().length ?? 0) > 0
          : draft.rootFolderName.trim().length > 0;

  const busy = migrating || savingSwitch;

  const handleConfirm = async () => {
    if (!canConfirm || busy) return;
    const baseTarget: DriveSyncConfig = {
      ...draft,
      mode: targetMode,
      iCloudFolderName: draft.iCloudFolderName?.trim() || 'Charkle',
      iCloudCustomFolderPath: draft.iCloudCustomFolderPath?.trim() || '',
      webDAVServerURL: trimmedWebdavUrl,
      webDAVUsername: draft.webDAVUsername.trim(),
      webDAVRemotePath: draft.webDAVRemotePath.trim() || '/Charkle',
      localLibraryPath: draft.localLibraryPath.trim(),
      rootFolderName: draft.rootFolderName.trim() || 'Charkle',
      backends: [],
    };
    const pwd = webdavPassword.length > 0 ? webdavPassword : undefined;
    if (action === 'migrate') {
      const report = await runStorageMigration(baseTarget, pwd);
      if (report) {
        onMigrated?.(report);
        onClose();
      }
    } else {
      setSavingSwitch(true);
      try {
        const ok = await saveSyncConfig(baseTarget, pwd);
        if (ok) onClose();
      } finally {
        setSavingSwitch(false);
      }
    }
  };

  return (
    <SettingsSubModal
      open={open}
      onClose={onClose}
      title={
        <span className="inline-flex items-center gap-2">
          <ArrowSwap16Regular className="w-4 h-4 shrink-0" />
          <span>更改或转移素材库位置</span>
        </span>
      }
      subtitle={`当前位置：${activeStorageLocationSummary(syncConfig, diagnostics?.dataDir)}`}
      width="md"
      footer={
        <>
          <SettingsButton variant="standard" disabled={busy} onClick={onClose}>
            取消
          </SettingsButton>
          <SettingsButton
            variant="accent"
            loading={busy}
            disabled={!canConfirm}
            onClick={() => void handleConfirm()}
          >
            {action === 'migrate'
              ? migrating
                ? '正在迁移素材库…'
                : '开始无损迁移'
              : savingSwitch
                ? '正在保存…'
                : '切换至该位置'}
          </SettingsButton>
        </>
      }
    >
      <div className="flex flex-col gap-1.5">
        <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">操作方式</span>
        <SegmentedControl<LocationWizardAction>
          value={action}
          onChange={setAction}
          ariaLabel="素材库迁移方式"
          options={[
            { value: 'migrate', label: '完整无损迁移（推荐）' },
            { value: 'switchOnly', label: '仅切换指向位置' },
          ]}
        />
      </div>

      <div className="flex flex-col gap-1.5">
        <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">目标存储方式</span>
        <SegmentedControl<DriveTransportMode>
          value={targetMode}
          onChange={(mode) => setDraft({ ...draft, mode })}
          ariaLabel="目标存储方式"
          options={[
            { value: 'directAPIWithGDirect', label: 'Google Drive' },
            { value: 'iCloudDrive', label: 'iCloud Drive' },
            { value: 'webDAV', label: 'WebDAV 云盘' },
            { value: 'localOnly', label: '纯本地文件夹' },
          ]}
        />
      </div>

      {targetMode === 'directAPIWithGDirect' && (
        <div className="flex flex-col gap-2.5">
          <label className="flex flex-col gap-1">
            <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
              目标 Google Drive 路径
            </span>
            <SettingsInput
              type="text"
              value={draft.rootFolderName}
              onChange={(e) => setDraft({ ...draft, rootFolderName: e.target.value })}
              placeholder="Charkle 或 Design/Charkle"
            />
          </label>
          {!hasReadyGoogleAccount && (
            <div className="rounded-[var(--win-radius-control)] bg-[var(--settings-warning)]/10 border border-[var(--settings-warning)]/25 px-3 py-2 flex items-center justify-between gap-2 text-[12px]">
              <span className="inline-flex items-center gap-1.5 text-[var(--text-secondary)]">
                <Info16Regular className="w-3.5 h-3.5 text-[var(--settings-warning)] shrink-0" />
                迁移到 Google Drive 前请先在「云同步」完成账号登录。
              </span>
              <SettingsButton
                variant="standard"
                size="xs"
                onClick={() => {
                  onClose();
                  setSettingsTab('sync');
                }}
              >
                前往云同步
              </SettingsButton>
            </div>
          )}
        </div>
      )}

      {targetMode === 'iCloudDrive' && (
        <div className="flex flex-col gap-2.5">
          <label className="flex flex-col gap-1">
            <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
              iCloud Drive 目录名
            </span>
            <SettingsInput
              type="text"
              value={draft.iCloudFolderName ?? 'Charkle'}
              onChange={(e) => setDraft({ ...draft, iCloudFolderName: e.target.value })}
              placeholder="Charkle"
            />
          </label>
          <div className="flex flex-col gap-1">
            <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
              自定义 iCloud Drive 路径（可选）
            </span>
            <div className="flex gap-2">
              <SettingsInput
                type="text"
                value={draft.iCloudCustomFolderPath ?? ''}
                onChange={(e) => setDraft({ ...draft, iCloudCustomFolderPath: e.target.value })}
                placeholder={
                  iCloudAvailability?.systemCloudDocsPath
                    ? `自动检测：${iCloudAvailability.systemCloudDocsPath}`
                    : '选择本机 Windows 版 iCloud Drive 目录'
                }
                className="flex-1"
              />
              <SettingsButton
                variant="standard"
                onClick={async () => {
                  const picked = await getTransport().pickDirectoryDialog('选择 iCloud Drive 目录');
                  if (picked) setDraft({ ...draft, iCloudCustomFolderPath: picked });
                }}
              >
                选择文件夹…
              </SettingsButton>
            </div>
          </div>
        </div>
      )}

      {targetMode === 'webDAV' && (
        <div className="flex flex-col gap-2">
          <SettingsInput
            type="text"
            value={draft.webDAVServerURL}
            onChange={(e) => setDraft({ ...draft, webDAVServerURL: e.target.value })}
            placeholder="服务器地址（如 https://dav.jianguoyun.com/dav/）"
          />
          {showWebdavUrlError && (
            <span className="text-[11px] text-[var(--settings-warning)]">
              请输入以 https:// 或 http:// 开头的有效服务器地址
            </span>
          )}
          <div className="grid grid-cols-2 gap-2">
            <SettingsInput
              type="text"
              value={draft.webDAVUsername}
              onChange={(e) => setDraft({ ...draft, webDAVUsername: e.target.value })}
              placeholder="用户名"
            />
            <SettingsInput
              type="password"
              value={webdavPassword}
              onChange={(e) => setWebdavPassword(e.target.value)}
              placeholder={hasWebdavPassword ? '应用密码（留空沿用已存）' : '应用密码'}
            />
          </div>
          <SettingsInput
            type="text"
            value={draft.webDAVRemotePath}
            onChange={(e) => setDraft({ ...draft, webDAVRemotePath: e.target.value })}
            placeholder="远端保存路径（如 /Charkle）"
          />
        </div>
      )}

      {targetMode === 'localOnly' && (
        <div className="flex flex-col gap-1">
          <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
            目标本机文件夹路径
          </span>
          <div className="flex gap-2">
            <SettingsInput
              type="text"
              value={draft.localLibraryPath}
              onChange={(e) => setDraft({ ...draft, localLibraryPath: e.target.value })}
              placeholder="例如：D:\Pictures\Charkle"
              className="flex-1"
            />
            <SettingsButton
              variant="standard"
              onClick={async () => {
                const picked = await getTransport().pickDirectoryDialog('选择素材库保存文件夹');
                if (picked) setDraft({ ...draft, localLibraryPath: picked });
              }}
            >
              选择文件夹…
            </SettingsButton>
          </div>
        </div>
      )}

      <div className="rounded-[var(--win-radius-card)] bg-[var(--settings-subtle)] border border-[var(--win-stroke-divider)] p-3 flex flex-col gap-1">
        <span className="text-[12px] font-semibold text-[var(--text-primary)]">
          {action === 'migrate' ? '无损迁移流程' : '仅切换说明'}
        </span>
        <p className="text-[11.5px] text-[var(--text-secondary)] leading-relaxed whitespace-pre-line">
          {action === 'migrate'
            ? '1. 验证目标位置连通与可写性，避免中断损坏原库；\n2. 自动补全拉取尚未缓存在本机的云端原件；\n3. 将全部文件夹、素材原件与情绪板完整写入新位置并切换为默认存储。'
            : '仅将 Charkle 指向新位置并保存配置，不搬运原位置的现有文件；适合接入已有云端或本地素材库。'}
        </p>
      </div>
    </SettingsSubModal>
  );
};

// =========================================================================
// Pane 1: 通用 (GeneralSettingsPane)
// =========================================================================

const THEME_CARDS: Array<{
  mode: ThemeMode;
  title: string;
  subtitle: string;
  icon: React.ReactNode;
}> = [
  {
    mode: 'system',
    title: '跟随系统',
    subtitle: '自动同步浅色与深色',
    icon: <Desktop16Regular className="w-4 h-4" />,
  },
  {
    mode: 'light',
    title: '浅色画廊',
    subtitle: '柔和暖白画布底色',
    icon: <WeatherSunny16Regular className="w-4 h-4" />,
  },
  {
    mode: 'dark',
    title: '深色画廊',
    subtitle: '低眩光专注看图',
    icon: <WeatherMoon16Regular className="w-4 h-4" />,
  },
];

export const GeneralSettingsPane: React.FC = () => {
  const themeMode = useCoordinatorStore((s) => s.themeMode);
  const setThemeMode = useCoordinatorStore((s) => s.setThemeMode);
  const accentSource = useCoordinatorStore((s) => s.accentSource);
  const setAccentSource = useCoordinatorStore((s) => s.setAccentSource);
  const workspaceTintSource = useCoordinatorStore((s) => s.workspaceTintSource);
  const setWorkspaceTintSource = useCoordinatorStore((s) => s.setWorkspaceTintSource);
  const surfaceState = useCoordinatorStore((s) => s.surfaceState);
  const layoutMode = useCoordinatorStore((s) => s.layoutMode);
  const setLayoutMode = useCoordinatorStore((s) => s.setLayoutMode);
  const sidebarCollapsed = useCoordinatorStore((s) => s.sidebarCollapsed);
  const setSidebarCollapsed = useCoordinatorStore((s) => s.setSidebarCollapsed);
  const quickLookPreviewPrefs = useCoordinatorStore((s) => s.quickLookPreviewPrefs);
  const setQuickLookGlobalMode = useCoordinatorStore((s) => s.setQuickLookGlobalMode);
  const setQuickLookFormatMode = useCoordinatorStore((s) => s.setQuickLookFormatMode);
  const setQuickLookAutoPlayVideo = useCoordinatorStore((s) => s.setQuickLookAutoPlayVideo);
  const resetQuickLookPreviewPrefs = useCoordinatorStore((s) => s.resetQuickLookPreviewPrefs);
  const openOnboarding = useCoordinatorStore((s) => s.openOnboarding);
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const autostartSilent = useCoordinatorStore((s) => s.autostartSilent);
  const setAutostartSilent = useCoordinatorStore((s) => s.setAutostartSilent);
  const appPreferencesLoaded = useCoordinatorStore((s) => s.appPreferencesLoaded);
  const loadAppPreferences = useCoordinatorStore((s) => s.loadAppPreferences);
  const setStatusFeedback = useSyncAIStore((s) => s.setStatusFeedback);
  const isDark = useResolvedIsDark(themeMode);

  const [autostart, setAutostart] = useState(false);

  const customPreviewFormatCount = QUICKLOOK_ASSET_FORMAT_META.filter(
    (item) => quickLookPreviewPrefs.formatModes[item.key] !== 'global',
  ).length;
  const hasCustomQuickLookPrefs =
    quickLookPreviewPrefs.globalMode !== 'fillLeft' ||
    quickLookPreviewPrefs.autoPlayVideo ||
    customPreviewFormatCount > 0;

  const followWindowsAccent = accentSource === 'windows';
  const defaultStudioHex = isDark ? '#5B8DEF' : '#2A60E0';
  const systemAccentHex = surfaceState?.systemAccentHex?.trim() || null;
  const activeAccentHex =
    followWindowsAccent && systemAccentHex ? systemAccentHex.toUpperCase() : defaultStudioHex;
  const followDesktopBackdrop = workspaceTintSource === 'backdrop';
  const sampledBackdropHex =
    (surfaceState?.desktopBackdropHex?.trim() || systemAccentHex || '').toUpperCase() || null;

  useEffect(() => {
    void getTransport()
      .getDesktopIntegrationStatus()
      .then((st) => setAutostart(st.autostartEnabled))
      .catch(() => {});
    if (!appPreferencesLoaded) {
      void loadAppPreferences();
    }
  }, [appPreferencesLoaded, loadAppPreferences]);

  return (
    <div data-testid="settings-pane-general" className="flex flex-col gap-5">
      <SettingsSection title="外观与画廊">
        <div className="p-4 flex flex-col gap-3">
          <div className="flex flex-col gap-0.5">
            <div className="text-[13px] leading-[18px] font-medium text-[var(--text-primary)]">
              界面主题
            </div>
            <div className="text-[12px] leading-[16px] text-[var(--text-secondary)]">
              切换 Charkle 的画廊外观主题，点击立即生效。
            </div>
          </div>

          <div className="grid grid-cols-3 gap-2.5" role="radiogroup" aria-label="界面主题选择">
            {THEME_CARDS.map((card) => {
              const selected = themeMode === card.mode;
              return (
                <button
                  key={card.mode}
                  type="button"
                  role="radio"
                  aria-checked={selected}
                  onClick={() => {
                    void setThemeMode(card.mode);
                    setStatusFeedback(`已切换界面主题为「${card.title}」`, null);
                  }}
                  className={[
                    'charkle-pressable relative p-3 rounded-[var(--win-radius-card)] text-left cursor-pointer flex flex-col gap-1.5',
                    'focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]',
                    selected
                      ? 'bg-[var(--accent-soft)] border border-[var(--accent)]'
                      : 'bg-[var(--settings-subtle)] border border-[var(--win-stroke-card)] hover:bg-[var(--win-subtle-hover)]',
                  ].join(' ')}
                >
                  <div className="flex items-center justify-between">
                    <span
                      className={
                        selected ? 'text-[var(--accent)]' : 'text-[var(--text-secondary)]'
                      }
                    >
                      {card.icon}
                    </span>
                    {selected && (
                      <CheckmarkCircle16Filled className="w-4 h-4 text-[var(--accent)] shrink-0" />
                    )}
                  </div>
                  <div className="text-[13px] leading-[18px] font-semibold text-[var(--text-primary)]">
                    {card.title}
                  </div>
                  <div className="text-[11.5px] leading-[16px] text-[var(--text-secondary)]">
                    {card.subtitle}
                  </div>
                </button>
              );
            })}
          </div>
        </div>

        {surfaceState?.backdrop === 'mica' && surfaceState.transparencyEnabled === false && (
          <>
            <SettingsCardDivider />
            <div data-testid="settings-transparency-prompt">
              <SettingsRow
                title="系统透明效果未开启"
                subtitle="开启 Windows 透明效果后，窗口标题栏与侧边栏将呈现柔和的桌面透色"
              >
                <SettingsButton
                  variant="standard"
                  onClick={() => {
                    void getTransport()
                      .openExternalUrl('ms-settings:colors')
                      .catch((err) => {
                        pushToast({
                          message:
                            err instanceof Error ? err.message : '无法打开 Windows 个性化设置',
                          tone: 'error',
                        });
                      });
                  }}
                >
                  打开系统设置
                  <Open16Regular className="w-3.5 h-3.5 shrink-0" />
                </SettingsButton>
              </SettingsRow>
            </div>
          </>
        )}

        <SettingsCardDivider />

        <div data-testid="settings-backdrop-tint-controls">
          <SettingsRow
            title="跟随桌面背景自动取色"
            subtitle={
              followDesktopBackdrop
                ? sampledBackdropHex
                  ? '已自动提取 Windows 桌面背景主色，统一装点侧边栏、标题栏、画廊与检查器'
                  : '已开启桌面背景自动取色，暂未读取到壁纸主色时将保持中性磨砂质感'
                : '关闭后窗口与内容面板将保持纯中性灰磨砂质感，不随桌面壁纸变色'
            }
          >
            <span
              data-testid="settings-backdrop-tint-swatch"
              className="inline-flex items-center gap-1.5 h-7 px-2 rounded-[var(--win-radius-control)] bg-[var(--settings-subtle)] border border-[var(--win-stroke-card)] text-[11.5px] font-medium charkle-mono text-[var(--text-primary)] shrink-0"
            >
              <span
                aria-hidden="true"
                style={{
                  backgroundColor:
                    followDesktopBackdrop && sampledBackdropHex
                      ? sampledBackdropHex
                      : isDark
                        ? '#1D1F24'
                        : '#F3F3F3',
                }}
                className="w-3 h-3 rounded-[3px] border border-black/15 dark:border-white/20 shrink-0"
              />
              <span>{followDesktopBackdrop && sampledBackdropHex ? sampledBackdropHex : '中性'}</span>
            </span>
            <Switch
              checked={followDesktopBackdrop}
              ariaLabel="跟随桌面背景自动取色"
              onCheckedChange={(checked) => {
                setWorkspaceTintSource(checked ? 'backdrop' : 'neutral');
                setStatusFeedback(
                  checked ? '已开启跟随桌面背景自动取色' : '已切换为纯中性灰磨砂背景',
                  null,
                );
              }}
            />
          </SettingsRow>
        </div>

        <SettingsCardDivider />

        <SettingsRow
          title="画廊默认排布"
          subtitle="打开全部素材或文件夹时默认采用的浏览视图（Ctrl+1 / 2 / 3 / 4 / 5）"
        >
          <div className="w-[188px]">
            <CustomSelect<GalleryLayoutMode>
              value={layoutMode}
              onChange={setLayoutMode}
              ariaLabel="默认画廊布局"
              options={[
                { value: 'verticalMasonry', label: '纵向瀑布流 (Ctrl+1)' },
                { value: 'horizontalJustified', label: '横向等高行 (Ctrl+2)' },
                { value: 'galleryFilmstrip', label: '画廊视图 (Ctrl+3)' },
                { value: 'ringGallery', label: '环形画廊 (Ctrl+4)' },
                { value: 'compactList', label: '紧凑索引 (Ctrl+5)' },
              ]}
            />
          </div>
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="启动时收起侧边栏为精简图标栏"
          subtitle="随时按 Ctrl+\ 一键展开或收起，左下角齿轮按钮可随时打开设置"
        >
          <SettingsSwitch
            checked={sidebarCollapsed}
            onChange={setSidebarCollapsed}
            ariaLabel="收起侧边栏为精简图标栏"
          />
        </SettingsRow>
      </SettingsSection>

      <SettingsSection
        title="快速预览与影院模式"
        caption="可按不同收藏格式分别设定，默认跟随全局"
        data-testid="settings-quicklook-preview-modes"
        action={
          hasCustomQuickLookPrefs ? (
            <SettingsButton
              variant="subtle"
              size="xs"
              data-testid="settings-quicklook-modes-reset"
              onClick={() => {
                resetQuickLookPreviewPrefs();
                setStatusFeedback('已恢复默认快速预览模式设置', null);
              }}
            >
              恢复默认
            </SettingsButton>
          ) : undefined
        }
      >
        <SettingsRow
          title="全局默认预览模式"
          subtitle="预览右侧配有可折叠「隐藏栏」：不隐藏时详情占满左侧预览；隐藏后自动启用沉浸影院模式"
        >
          <SegmentedControl<QuickLookPreviewMode>
            value={quickLookPreviewPrefs.globalMode}
            onChange={(next) => {
              setQuickLookGlobalMode(next);
              setStatusFeedback(
                next === 'cinema'
                  ? '全局快速预览默认模式已设为「影院模式」'
                  : '全局快速预览默认模式已设为「占满左侧」',
                null,
              );
            }}
            ariaLabel="全局默认快速预览模式"
            options={[
              { value: 'fillLeft', label: '占满左侧' },
              { value: 'cinema', label: '影院模式' },
            ]}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="打开视频时自动播放"
          subtitle="默认关闭（打开视频保持暂停）；开启后在快速预览与胶片视图打开视频将自动播放"
          data-testid="settings-quicklook-autoplay-video-row"
        >
          <SettingsSwitch
            checked={quickLookPreviewPrefs.autoPlayVideo}
            ariaLabel="打开视频时自动播放"
            onChange={(checked) => {
              setQuickLookAutoPlayVideo(checked);
              setStatusFeedback(
                checked ? '已开启打开视频时自动播放' : '已设为打开视频默认不自动播放',
                null,
              );
            }}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <div className="px-4 py-3 flex flex-col gap-2">
          <div className="flex items-center justify-between gap-2">
            <span className="text-[12px] font-semibold text-[var(--text-secondary)]">
              按收藏格式单独设置
            </span>
            <span className="text-[11px] text-[var(--text-tertiary)] charkle-tabular">
              {customPreviewFormatCount > 0
                ? `已自定义 ${customPreviewFormatCount} 项，其余跟随全局（${quickLookPreviewPrefs.globalMode === 'cinema' ? '影院模式' : '占满左侧'}）`
                : `当前全部跟随全局（${quickLookPreviewPrefs.globalMode === 'cinema' ? '影院模式' : '占满左侧'}）`}
            </span>
          </div>

          <div className="flex flex-col divide-y divide-[var(--win-stroke-divider)] rounded-[var(--win-radius-control)] border border-[var(--win-stroke-card)] bg-[var(--settings-subtle)]/55 overflow-hidden">
            {QUICKLOOK_ASSET_FORMAT_META.map((fmt) => {
              const currentValue = quickLookPreviewPrefs.formatModes[fmt.key] ?? 'global';
              return (
                <div
                  key={fmt.key}
                  data-testid={`settings-preview-format-row-${fmt.key}`}
                  className="px-3 py-2 flex items-center justify-between gap-3 flex-wrap"
                >
                  <div className="min-w-0 flex-1">
                    <div className="text-[12.5px] font-medium text-[var(--text-primary)] truncate">
                      {fmt.label}
                    </div>
                    <div className="text-[11px] text-[var(--text-tertiary)] truncate">
                      {fmt.description}
                    </div>
                  </div>
                  <SegmentedControl<QuickLookFormatModeSetting>
                    value={currentValue}
                    onChange={(next) => {
                      setQuickLookFormatMode(fmt.key, next);
                    }}
                    ariaLabel={`${fmt.label}预览模式`}
                    options={[
                      { value: 'global', label: '全局' },
                      { value: 'fillLeft', label: '占满左侧' },
                      { value: 'cinema', label: '影院模式' },
                    ]}
                  />
                </div>
              );
            })}
          </div>
        </div>
      </SettingsSection>

      <SettingsSection title="强调色" data-testid="settings-accent-controls">
        <SettingsRow
          icon={<Color20Regular className="w-[18px] h-[18px]" />}
          title="跟随 Windows 系统强调色"
          subtitle={
            followWindowsAccent
              ? systemAccentHex
                ? '已同步 Windows 个性化强调色，并自动完成浅/深色对比度校准'
                : '已开启系统强调色跟随；未读取到系统强调色时将保持工作室钴蓝'
              : '默认使用工作室钴蓝（#2A60E0 / #5B8DEF）；开启后同步 Windows 个性化强调色'
          }
        >
          <span
            data-testid="settings-accent-swatch"
            className="inline-flex items-center gap-1.5 h-7 px-2 rounded-[var(--win-radius-control)] bg-[var(--settings-subtle)] border border-[var(--win-stroke-card)] text-[11.5px] font-medium charkle-mono text-[var(--text-primary)] shrink-0"
          >
            <span
              aria-hidden="true"
              style={{ backgroundColor: activeAccentHex }}
              className="w-3 h-3 rounded-[3px] border border-black/15 dark:border-white/20 shrink-0"
            />
            <span>{activeAccentHex}</span>
          </span>
          <Switch
            checked={followWindowsAccent}
            ariaLabel="跟随 Windows 系统强调色"
            onCheckedChange={(checked) => {
              setAccentSource(checked ? 'windows' : 'studio');
              setStatusFeedback(
                checked ? '已开启跟随 Windows 系统强调色' : '已恢复默认工作室钴蓝强调色',
                null,
              );
            }}
          />
        </SettingsRow>
      </SettingsSection>

      <SettingsSection title="系统集成">
        <SettingsRow
          title="开机自动启动 Charkle"
          subtitle={
            autostartSilent
              ? '登录 Windows 后自动在后台静默启动，驻留系统托盘保持全局快捷键与顶部浮窗待命'
              : '登录 Windows 后自动启动 Charkle 并打开主窗口'
          }
        >
          <SettingsSwitch
            checked={autostart}
            ariaLabel="开机自动启动 Charkle"
            onChange={async (next) => {
              try {
                const applied = await getTransport().setAutostartEnabled(next);
                setAutostart(applied);
                pushToast({
                  message: applied
                    ? autostartSilent
                      ? '已开启开机自启动（后台静默运行）'
                      : '已开启开机自启动'
                    : '已关闭开机自启动',
                  tone: 'info',
                });
              } catch (err) {
                pushToast({
                  message: err instanceof Error ? err.message : '切换开机自启动失败',
                  tone: 'error',
                });
              }
            }}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          data-testid="settings-autostart-silent-row"
          title="开机后台静默启动"
          subtitle={
            autostart
              ? '开机自启时不弹出主窗口，仅在系统托盘后台隐秘运行；点击托盘图标或悬浮窗可随时打开主窗口'
              : '请先开启「开机自动启动 Charkle」；开启后登录 Windows 时将隐藏主窗口并在系统托盘静默运行'
          }
          disabled={!autostart}
        >
          <SettingsSwitch
            checked={autostartSilent}
            disabled={!autostart}
            ariaLabel="开机后台静默启动"
            onChange={async (next) => {
              await setAutostartSilent(next);
              pushToast({
                message: next
                  ? '已开启开机后台静默启动，下次登录将驻留系统托盘'
                  : '已关闭开机后台静默启动，下次登录将打开主窗口',
                tone: 'info',
              });
            }}
          />
        </SettingsRow>
      </SettingsSection>

      <SettingsSection title="入门与帮助">
        <SettingsRow
          title="快速上手引导"
          subtitle="重新配置素材库存储、顶部浮窗、AI 智能与外观偏好（每步均可跳过）"
        >
          <SettingsButton variant="accent" onClick={openOnboarding}>
            重新查看
          </SettingsButton>
        </SettingsRow>
      </SettingsSection>
    </div>
  );
};

// =========================================================================
// Pane 2: 素材库 (LibrarySettingsPane) — mirrors LibrarySettingsPane.swift 1:1
// =========================================================================

export const LibrarySettingsPane: React.FC = () => {
  const setSettingsTab = useCoordinatorStore((s) => s.setSettingsTab);
  const closeSettings = useCoordinatorStore((s) => s.closeSettings);
  const openQuickLook = useCoordinatorStore((s) => s.openQuickLook);
  const openDeduplication = useCoordinatorStore((s) => s.openDeduplication);
  const videoDownloadStoragePolicy = useCoordinatorStore((s) => s.videoDownloadStoragePolicy);
  const setVideoDownloadStoragePolicy = useCoordinatorStore((s) => s.setVideoDownloadStoragePolicy);
  const localImportMode = useCoordinatorStore((s) => s.localImportMode);
  const setLocalImportMode = useCoordinatorStore((s) => s.setLocalImportMode);
  const renameFileWithTitle = useCoordinatorStore((s) => s.renameFileWithTitle);
  const setRenameFileWithTitle = useCoordinatorStore((s) => s.setRenameFileWithTitle);
  const syncConfig = useSyncAIStore((s) => s.syncConfig);
  const cacheStats = useSyncAIStore((s) => s.cacheStats);
  const downloadedVideoCache = useSyncAIStore((s) => s.downloadedVideoCache);
  const loadingVideoCache = useSyncAIStore((s) => s.loadingVideoCache);
  const diagnostics = useSyncAIStore((s) => s.diagnostics);
  const syncing = useSyncAIStore((s) => s.syncing);
  const migrating = useSyncAIStore((s) => s.migrating);
  const lastMigrationReport = useSyncAIStore((s) => s.lastMigrationReport);
  const setCacheBudgetBytes = useSyncAIStore((s) => s.setCacheBudgetBytes);
  const evictCacheNow = useSyncAIStore((s) => s.evictCacheNow);
  const refreshDownloadedVideoCache = useSyncAIStore((s) => s.refreshDownloadedVideoCache);
  const syncNow = useSyncAIStore((s) => s.syncNow);
  const openDirectoryInExplorer = useSyncAIStore((s) => s.openDirectoryInExplorer);
  const releaseBookmarkLocalVideos = useLibraryStore((s) => s.releaseBookmarkLocalVideos);
  const releaseAllDownloadedVideoCache = useLibraryStore((s) => s.releaseAllDownloadedVideoCache);

  const cfg = syncConfig ?? DEFAULT_SYNC_CONFIG;
  const budgetGb = Math.max(
    2,
    Math.min(100, Math.round((cacheStats?.budgetBytes ?? 10 * 1024 ** 3) / 1024 ** 3)),
  );
  const [sliderGb, setSliderGb] = useState(budgetGb);
  const [showWizard, setShowWizard] = useState(false);
  const [evicting, setEvicting] = useState(false);
  const [releasingAllMode, setReleasingAllMode] = useState<null | 'temp' | 'all'>(null);
  const [confirmReleasePinned, setConfirmReleasePinned] = useState(false);
  const [releasingVideoAssetIds, setReleasingVideoAssetIds] = useState<Set<string>>(
    () => new Set(),
  );
  const releasingAllVideos = releasingAllMode !== null;
  const anyRowReleasing = releasingVideoAssetIds.size > 0;

  useEffect(() => {
    setSliderGb(budgetGb);
  }, [budgetGb]);

  useEffect(() => {
    void refreshDownloadedVideoCache();
  }, [refreshDownloadedVideoCache]);

  const downloadedVideoBytes =
    cacheStats?.downloadedVideoBytes ??
    downloadedVideoCache.reduce((sum, item) => sum + Math.max(0, item.fileSizeBytes), 0);
  const downloadedVideoCount = cacheStats?.downloadedVideoCount ?? downloadedVideoCache.length;
  const reclaimableVideoCount =
    cacheStats?.reclaimableVideoCount ??
    downloadedVideoCache.filter((item) => !item.pinnedOffline).length;
  const reclaimableVideoBytes =
    cacheStats?.reclaimableVideoBytes ??
    downloadedVideoCache
      .filter((item) => !item.pinnedOffline)
      .reduce((sum, item) => sum + Math.max(0, item.fileSizeBytes), 0);

  const thumbBytes = cacheStats?.thumbnailBytes ?? 0;
  const origBytes = cacheStats?.originalCacheBytes ?? 0;
  const pinnedBytes = cacheStats?.pinnedOfflineBytes ?? 0;
  const totalUsed = thumbBytes + origBytes + pinnedBytes;
  const barScale = Math.max(1, totalUsed, cacheStats?.budgetBytes ?? 1);

  const thumbPct = thumbBytes > 0 ? Math.min(45, Math.max(2, (thumbBytes / barScale) * 100)) : 0;
  const origPct = origBytes > 0 ? Math.min(45, Math.max(2, (origBytes / barScale) * 100)) : 0;
  const pinPct = pinnedBytes > 0 ? Math.min(45, Math.max(2, (pinnedBytes / barScale) * 100)) : 0;

  const enabledBackendList = enabledBackends(cfg);
  const isMultiBackend = enabledBackendList.length > 1;
  const storageHeadline = isMultiBackend
    ? `多后端同时同步（${enabledBackendList.length} 个）`
    : storageModeHeadline(cfg.mode);
  const isSingleLocal = !isMultiBackend && cfg.mode === 'localOnly';

  return (
    <div data-testid="settings-pane-library" className="flex flex-col gap-5">
      <SettingsSection title="当前存储位置">
        <SettingsRow
          title={storageHeadline}
          subtitle={activeStorageLocationSummary(cfg, diagnostics?.dataDir)}
          subtitleTone={isSingleLocal ? 'default' : 'positive'}
        >
          {isSingleLocal ? (
            <SettingsButton
              variant="standard"
              onClick={() =>
                void openDirectoryInExplorer(cfg.localLibraryPath || diagnostics?.dataDir || '')
              }
            >
              <FolderOpen16Regular className="w-3.5 h-3.5 shrink-0" />
              打开文件夹
            </SettingsButton>
          ) : (
            <SettingsButton variant="standard" onClick={() => setSettingsTab('sync')}>
              同步设置
            </SettingsButton>
          )}

          <SettingsButton
            variant="accent"
            disabled={syncing || migrating}
            onClick={() => setShowWizard(true)}
          >
            更改或转移…
          </SettingsButton>
        </SettingsRow>

        {isSingleLocal && (
          <>
            <SettingsCardDivider />
            <SettingsRow
              title="本机目录同步检查"
              subtitle="手动扫描当前本机文件夹内新增的文件并补齐索引"
            >
              <SettingsButton
                variant="standard"
                loading={syncing}
                onClick={() => void syncNow()}
              >
                <ArrowSync16Regular
                  className={`w-3.5 h-3.5 shrink-0 ${syncing ? 'animate-spin motion-reduce:animate-none' : ''}`}
                />
                立即扫描
              </SettingsButton>
            </SettingsRow>
          </>
        )}

        {lastMigrationReport && (
          <div
            data-testid="storage-migration-report"
            className="mx-4 mb-3 rounded-[var(--win-radius-control)] bg-[var(--settings-positive)]/10 border border-[var(--settings-positive)]/25 p-3 text-[12px] text-[var(--text-primary)] flex items-center gap-2"
          >
            <CheckmarkCircle16Filled className="w-4 h-4 text-[var(--settings-positive)] shrink-0" />
            <span>
              素材库已迁移至「{lastMigrationReport.targetLocation}」：
              {lastMigrationReport.migratedAssets} 项素材、{lastMigrationReport.migratedFolders}{' '}
              个文件夹、{lastMigrationReport.migratedBoards} 块情绪板。
            </span>
          </div>
        )}

        <InlineGuideDisclosure title="切换存储方式会丢失素材吗？怎么安全搬家">
          <SettingsGuideStep
            number="1"
            title="选择「完整无损迁移（推荐）」不会丢失任何内容"
            detail="Charkle 会先验证新位置可写、自动拉取尚未缓存在本机的云端原件，再把全部文件夹、原图与情绪板写入新位置。"
          />
          <SettingsGuideStep
            number="2"
            title="「仅切换指向位置」适合接入已有素材库"
            detail="如果你在另一台电脑或云盘已有现成的 Charkle 目录，仅切换指向即可直接连接，不搬运本机现有文件。"
          />
          <SettingsGuideStep
            number="3"
            title="随时可在 Google Drive、iCloud Drive、WebDAV 与纯本地之间互迁"
            detail="原始文件均按可读文件夹保存，不锁定专有格式，在文件资源管理器或网盘网页端都能直接查看；也支持在「云同步」同时连接多个后端。"
          />
        </InlineGuideDisclosure>
      </SettingsSection>

      <SettingsSection title="导入与智能整理">
        <SettingsRow
          title="本地文件导入方式"
          subtitle="移动：核对一致后把原文件移到系统回收站；连接：原文件保留在原处，仅云同步时上传"
        >
          <SegmentedControl<LocalImportMode>
            value={localImportMode}
            onChange={(mode) => void setLocalImportMode(mode)}
            ariaLabel="本地文件导入方式"
            options={[
              { value: 'ask', label: '每次询问' },
              { value: 'copy', label: '复制' },
              { value: 'move', label: '移动' },
              { value: 'link', label: '连接' },
            ]}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="改标题时同时重命名文件"
          subtitle="仅在检查器手动改单条素材标题时生效，不覆盖同目录已有文件"
        >
          <SegmentedControl<RenameFileWithTitleMode>
            value={renameFileWithTitle}
            onChange={(mode) => void setRenameFileWithTitle(mode)}
            ariaLabel="改标题时同时重命名文件"
            options={[
              { value: 'ask', label: '每次询问' },
              { value: 'always', label: '总是' },
            ]}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="外部素材包导入"
          subtitle="无损导入 .eaglepack 压缩包或 .library 素材库目录（保留文件夹层级、配色、标签、评分与注释）；也可直接拖拽到主窗口"
        >
          <SettingsButton
            variant="standard"
            onClick={() => {
              closeSettings();
              void runMaterialPackageImport('files');
            }}
          >
            <FolderOpen16Regular className="w-3.5 h-3.5 shrink-0" />
            选择素材包 (.eaglepack)…
          </SettingsButton>
          <SettingsButton
            variant="standard"
            onClick={() => {
              closeSettings();
              void runMaterialPackageImport('directory');
            }}
          >
            <FolderOpen16Regular className="w-3.5 h-3.5 shrink-0" />
            选择素材库目录 (.library)…
          </SettingsButton>
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="全媒体智能去重"
          subtitle="纯本机确定性算法扫描全部 8 类媒体的重复与压缩副本，自动评选最高画质母版并无损改绑情绪板引用"
        >
          <SettingsButton
            variant="accent"
            onClick={() => {
              closeSettings();
              openDeduplication({ type: 'allActive' });
            }}
          >
            <Sparkle16Regular className="w-3.5 h-3.5 shrink-0" />
            扫描重复素材…
          </SettingsButton>
        </SettingsRow>
      </SettingsSection>

      <SettingsSection title="本机缓存空间">
        <div className="px-4 py-3.5 flex flex-col gap-3">
          <div className="flex items-baseline justify-between gap-2">
            <span className="text-[13px] font-medium text-[var(--text-primary)]">
              已使用本机缓存
            </span>
            <span className="text-[12px] font-medium text-[var(--text-secondary)] charkle-tabular">
              {formatBytes(totalUsed)} / {sliderGb} GB 上限
            </span>
          </div>

          {/* 3-segment proportional stacked bar */}
          <div className="h-[16px] w-full rounded-[var(--win-radius-control)] bg-[var(--settings-subtle)] p-[3px] flex items-center gap-[2px] overflow-hidden">
            {thumbPct > 0 && (
              <div
                style={{ width: `${thumbPct}%`, backgroundColor: '#4E7D96' }}
                className="h-full rounded-[2px]"
              />
            )}
            {origPct > 0 && (
              <div
                style={{ width: `${origPct}%`, backgroundColor: '#D4A373' }}
                className="h-full rounded-[2px]"
              />
            )}
            {pinPct > 0 && (
              <div
                style={{ width: `${pinPct}%`, backgroundColor: '#6B8E76' }}
                className="h-full rounded-[2px]"
              />
            )}
          </div>

          <div className="grid grid-cols-3 gap-3">
            <div className="flex items-center gap-2">
              <span className="h-2 w-2 rounded-full shrink-0" style={{ backgroundColor: '#4E7D96' }} />
              <div className="min-w-0">
                <div className="text-[11px] text-[var(--text-secondary)] truncate">画廊预览图</div>
                <div className="text-[12px] font-semibold text-[var(--text-primary)] charkle-tabular">
                  {formatBytes(thumbBytes)}
                </div>
              </div>
            </div>
            <div className="flex items-center gap-2">
              <span className="h-2 w-2 rounded-full shrink-0" style={{ backgroundColor: '#D4A373' }} />
              <div className="min-w-0">
                <div className="text-[11px] text-[var(--text-secondary)] truncate">
                  临时原件（{cacheStats?.cachedOriginalCount ?? 0} 项）
                </div>
                <div className="text-[12px] font-semibold text-[var(--text-primary)] charkle-tabular">
                  {formatBytes(origBytes)}
                </div>
              </div>
            </div>
            <div className="flex items-center gap-2">
              <span className="h-2 w-2 rounded-full shrink-0" style={{ backgroundColor: '#6B8E76' }} />
              <div className="min-w-0">
                <div className="text-[11px] text-[var(--text-secondary)] truncate">
                  常驻离线（{cacheStats?.pinnedAssetCount ?? 0} 项）
                </div>
                <div className="text-[12px] font-semibold text-[var(--text-primary)] charkle-tabular">
                  {formatBytes(pinnedBytes)}
                </div>
              </div>
            </div>
          </div>
        </div>

        <SettingsCardDivider />

        <div className="px-4 py-3.5 flex flex-col gap-2">
          <div className="flex items-start justify-between gap-3">
            <div className="min-w-0">
              <div className="text-[13px] font-medium text-[var(--text-primary)]">
                临时原件缓存上限
              </div>
              <div className="text-[12px] text-[var(--text-secondary)] mt-0.5">
                超出上限时按最久未用自动回收，常驻离线素材与预览图不受影响
              </div>
            </div>
            <span className="text-[12.5px] font-semibold text-[var(--text-primary)] charkle-tabular shrink-0">
              {sliderGb} GB
            </span>
          </div>
          <CharkleSlider
            variant="standard"
            min={2}
            max={100}
            step={1}
            value={sliderGb}
            valueText={`${sliderGb} GB`}
            ariaLabel="本地缓存预算 GB"
            onChange={setSliderGb}
            onChangeEnd={(nextGb) => void setCacheBudgetBytes(nextGb * 1024 ** 3)}
            className="w-full"
          />
          <div className="flex items-center justify-between text-[11px] text-[var(--text-tertiary)] charkle-tabular">
            <span>2 GB</span>
            <span>100 GB</span>
          </div>
        </div>

        <SettingsCardDivider />

        <SettingsRow
          title="清理临时原件缓存"
          subtitle="立即释放未设为「始终保留在本地」的临时原件与未固定视频缓存，云端与本地原件安全保留"
        >
          <SettingsButton
            variant="standard"
            loading={evicting}
            disabled={syncing || migrating}
            onClick={async () => {
              setEvicting(true);
              try {
                await evictCacheNow();
              } finally {
                setEvicting(false);
              }
            }}
          >
            {evicting ? '清理中…' : '立即清理'}
          </SettingsButton>
        </SettingsRow>
      </SettingsSection>

      <SettingsSection
        title="已下载视频缓存"
        caption={
          downloadedVideoCount > 0
            ? `${downloadedVideoCount} 个视频 · ${formatBytes(downloadedVideoBytes)}`
            : '零本地占用'
        }
        data-testid="settings-video-cache-section"
      >
        <SettingsRow
          icon={<VideoClip16Regular className="w-[18px] h-[18px]" />}
          title="视频下载默认方式"
          subtitle="默认按需下载为本地临时缓存，随时可一键释放磁盘空间并完整保留书签、封面、笔记与片段标注"
        >
          <SegmentedControl<VideoDownloadStoragePolicy>
            value={videoDownloadStoragePolicy}
            onChange={setVideoDownloadStoragePolicy}
            ariaLabel="视频下载默认本地存储方式"
            options={[
              { value: 'temporaryCache', label: '临时缓存（推荐）' },
              { value: 'pinnedOffline', label: '常驻本地' },
            ]}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="已下载本地视频空间"
          subtitle={
            downloadedVideoCount > 0
              ? `当前共缓存 ${downloadedVideoCount} 个视频（${formatBytes(downloadedVideoBytes)}），其中可一键释放的临时视频 ${reclaimableVideoCount} 个（${formatBytes(reclaimableVideoBytes)}）`
              : '暂无已下载的本地视频缓存；所有 Bilibili / YouTube / 抖音 / 网页视频均保持在线流式零占用'
          }
        >
          <SettingsButton
            variant="standard"
            size="xs"
            disabled={loadingVideoCache || releasingAllVideos || anyRowReleasing}
            data-testid="settings-refresh-video-cache-btn"
            onClick={() => void refreshDownloadedVideoCache()}
          >
            <ArrowSync16Regular
              className={`w-3.5 h-3.5 shrink-0 ${loadingVideoCache ? 'animate-spin motion-reduce:animate-none' : ''}`}
            />
            刷新
          </SettingsButton>
          <SettingsButton
            variant="accent"
            size="xs"
            loading={releasingAllMode === 'temp'}
            disabled={
              reclaimableVideoCount === 0 ||
              releasingAllVideos ||
              anyRowReleasing ||
              syncing ||
              migrating
            }
            data-testid="settings-release-temp-video-cache-btn"
            onClick={async () => {
              setConfirmReleasePinned(false);
              setReleasingAllMode('temp');
              try {
                await releaseAllDownloadedVideoCache(false);
              } finally {
                setReleasingAllMode(null);
              }
            }}
          >
            <Cloud16Regular className="w-3.5 h-3.5 shrink-0" />
            {releasingAllMode === 'temp' ? '释放中…' : '一键释放临时视频'}
          </SettingsButton>
        </SettingsRow>

        {downloadedVideoCache.length > 0 && (
          <>
            <SettingsCardDivider />
            <div
              data-testid="settings-video-cache-list"
              className="px-4 py-3 flex flex-col gap-2"
            >
              <div className="flex items-center justify-between gap-2 text-[11.5px] text-[var(--text-secondary)] flex-wrap">
                <span>已下载视频明细（按占用空间排序）</span>
                {downloadedVideoCount > reclaimableVideoCount && (
                  confirmReleasePinned ? (
                    <span className="inline-flex items-center gap-2">
                      <span className="text-[var(--warning)] font-medium">
                        将同时释放 {downloadedVideoCount - reclaimableVideoCount} 个常驻本地视频？
                      </span>
                      <button
                        type="button"
                        data-testid="settings-confirm-release-all-including-pinned-btn"
                        disabled={releasingAllVideos || anyRowReleasing || syncing || migrating}
                        onClick={async () => {
                          setConfirmReleasePinned(false);
                          setReleasingAllMode('all');
                          try {
                            await releaseAllDownloadedVideoCache(true);
                          } finally {
                            setReleasingAllMode(null);
                          }
                        }}
                        className="text-[11.5px] font-semibold text-[var(--danger)] hover:underline disabled:opacity-50 cursor-pointer"
                      >
                        确认全部释放
                      </button>
                      <button
                        type="button"
                        disabled={releasingAllVideos}
                        onClick={() => setConfirmReleasePinned(false)}
                        className="text-[11.5px] font-medium text-[var(--text-secondary)] hover:underline cursor-pointer"
                      >
                        取消
                      </button>
                    </span>
                  ) : (
                    <button
                      type="button"
                      data-testid="settings-release-all-including-pinned-btn"
                      disabled={releasingAllVideos || anyRowReleasing || syncing || migrating}
                      onClick={() => setConfirmReleasePinned(true)}
                      className="text-[11.5px] font-medium text-[var(--accent)] hover:underline disabled:opacity-50 cursor-pointer"
                    >
                      {releasingAllMode === 'all'
                        ? '正在释放全部视频…'
                        : `含常驻项全部释放（${downloadedVideoCount}）`}
                    </button>
                  )
                )}
              </div>

              <div className="max-h-[220px] overflow-y-auto charkle-scroll flex flex-col divide-y divide-[var(--win-stroke-divider)] rounded-[var(--win-radius-control)] border border-[var(--win-stroke-card)] bg-[var(--settings-subtle)]/55">
                {downloadedVideoCache.map((item) => {
                  const durText = formatVideoDurationText(item.durationSeconds);
                  const isRowLoading = releasingVideoAssetIds.has(item.assetId);
                  const isBusy =
                    isRowLoading || releasingAllVideos || syncing || migrating;
                  return (
                    <div
                      key={item.assetId}
                      data-testid={`settings-video-cache-row-${item.assetId}`}
                      className="px-3 py-2 flex items-center justify-between gap-3"
                    >
                      <div className="min-w-0 flex-1 flex flex-col gap-0.5">
                        <div className="flex items-center gap-1.5 min-w-0">
                          <span className="text-[12.5px] font-medium text-[var(--text-primary)] truncate">
                            {item.title}
                          </span>
                          <span className="px-1.5 py-[0.5px] rounded-[var(--win-radius-control)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] text-[10px] font-medium text-[var(--text-secondary)] shrink-0">
                            {item.platformLabel}
                          </span>
                          {item.pinnedOffline && (
                            <span className="px-1.5 py-[0.5px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[10px] font-semibold shrink-0">
                              常驻本地
                            </span>
                          )}
                        </div>
                        <div className="flex items-center gap-2 text-[11px] text-[var(--text-tertiary)] charkle-tabular">
                          <span className="font-medium text-[var(--text-secondary)]">
                            {formatBytes(item.fileSizeBytes)}
                          </span>
                          {durText && <span>· {durText}</span>}
                          {item.clipCount > 0 && <span>· {item.clipCount} 个片段标注（安全保留）</span>}
                        </div>
                      </div>

                      <div className="flex items-center gap-1.5 shrink-0">
                        <SettingsButton
                          variant="subtle"
                          size="xs"
                          onClick={() => {
                            closeSettings();
                            openQuickLook(item.assetId, null);
                          }}
                        >
                          预览
                        </SettingsButton>
                        <SettingsButton
                          variant="standard"
                          size="xs"
                          loading={isRowLoading}
                          disabled={isBusy}
                          data-testid={`settings-release-video-item-${item.assetId}`}
                          onClick={async () => {
                            const id = item.assetId;
                            setReleasingVideoAssetIds((prev) => {
                              const next = new Set(prev);
                              next.add(id);
                              return next;
                            });
                            try {
                              await releaseBookmarkLocalVideos([id], undefined, {
                                allowPinned: true,
                              });
                            } finally {
                              setReleasingVideoAssetIds((prev) => {
                                if (!prev.has(id)) return prev;
                                const next = new Set(prev);
                                next.delete(id);
                                return next;
                              });
                            }
                          }}
                        >
                          释放
                        </SettingsButton>
                      </div>
                    </div>
                  );
                })}
              </div>
            </div>
          </>
        )}
      </SettingsSection>

      <StorageLocationWizardModal open={showWizard} onClose={() => setShowWizard(false)} />
    </div>
  );
};

// =========================================================================
// Pane 3: 云同步 (SyncSettingsPane) — mirrors SyncSettingsPane.swift 1:1
// =========================================================================

export const SyncSettingsPane: React.FC = () => {
  const setSettingsTab = useCoordinatorStore((s) => s.setSettingsTab);
  const syncConfig = useSyncAIStore((s) => s.syncConfig);
  const syncStatus = useSyncAIStore((s) => s.syncStatus);
  const iCloudAvailability = useSyncAIStore((s) => s.iCloudAvailability);
  const lastSyncReport = useSyncAIStore((s) => s.lastSyncReport);
  const lastMigrationReport = useSyncAIStore((s) => s.lastMigrationReport);
  const diagnostics = useSyncAIStore((s) => s.diagnostics);
  const syncing = useSyncAIStore((s) => s.syncing);
  const syncingBackendId = useSyncAIStore((s) => s.syncingBackendId);
  const signingInGoogle = useSyncAIStore((s) => s.signingInGoogle);
  const testingWebdav = useSyncAIStore((s) => s.testingWebdav);
  const testingBackend = useSyncAIStore((s) => s.testingBackend);
  const hasGoogleOAuthClient = useSyncAIStore((s) => s.hasGoogleOAuthClient);
  const saveSyncConfig = useSyncAIStore((s) => s.saveSyncConfig);
  const testWebdavConnection = useSyncAIStore((s) => s.testWebdavConnection);
  const testBackendConnection = useSyncAIStore((s) => s.testBackendConnection);
  const setBackendEnabled = useSyncAIStore((s) => s.setBackendEnabled);
  const setPrimaryBackend = useSyncAIStore((s) => s.setPrimaryBackend);
  const removeBackend = useSyncAIStore((s) => s.removeBackend);
  const syncBackend = useSyncAIStore((s) => s.syncBackend);
  const signInGoogleDrive = useSyncAIStore((s) => s.signInGoogleDrive);
  const signOutGoogleDrive = useSyncAIStore((s) => s.signOutGoogleDrive);
  const syncNow = useSyncAIStore((s) => s.syncNow);

  const [draft, setDraft] = useState<DriveSyncConfig>(syncConfig ?? DEFAULT_SYNC_CONFIG);
  const [showOAuthModal, setShowOAuthModal] = useState(false);
  const [showWebDAVModal, setShowWebDAVModal] = useState(false);
  const [showWizard, setShowWizard] = useState(false);
  const [editingBackend, setEditingBackend] = useState<{
    profile: SyncBackendProfile;
    isNew: boolean;
  } | null>(null);
  const [pendingDeleteBackend, setPendingDeleteBackend] = useState<SyncBackendProfile | null>(null);
  const [deletingBackend, setDeletingBackend] = useState(false);
  const [iCloudTestResult, setICloudTestResult] = useState<{ ok: boolean; text: string } | null>(
    null,
  );

  useEffect(() => {
    if (syncConfig && !showWebDAVModal && !showWizard && !editingBackend) {
      setDraft(syncConfig);
    }
  }, [syncConfig, showWebDAVModal, showWizard, editingBackend]);

  const persistQuiet = (next: DriveSyncConfig) => {
    const normalized = synchronizePrimaryFields(next);
    setDraft(normalized);
    void saveSyncConfig(normalized, undefined, { quiet: true });
  };

  const isBusy =
    syncing ||
    signingInGoogle ||
    testingWebdav ||
    testingBackend ||
    deletingBackend ||
    isSyncPhaseBusy(syncStatus);
  const isSyncingNow = syncing || isSyncPhaseBusy(syncStatus);
  const hasGDirect = Boolean(diagnostics?.gdirect.cliPath);

  const resolvedBackendsList = resolveBackends(draft);
  const hasAnyCloudBackend = resolvedBackendsList.some((b) => b.mode !== 'localOnly');
  const hasAnyGoogleBackend = resolvedBackendsList.some(
    (b) => b.mode === 'directAPIWithGDirect' || b.mode === 'gdirectMount',
  );
  const hasAnyICloudBackend = resolvedBackendsList.some((b) => b.mode === 'iCloudDrive');
  const hasAnyWebDAVBackend = resolvedBackendsList.some((b) => b.mode === 'webDAV');
  const primaryICloudBackend =
    resolvedBackendsList.find((b) => b.mode === 'iCloudDrive') ?? null;
  const primaryWebDAVBackend =
    resolvedBackendsList.find((b) => b.mode === 'webDAV') ?? null;

  const statusByBackendId = new Map<string, SyncBackendStatus>(
    (syncStatus?.backendStatuses ?? []).map((st) => [st.backendID, st]),
  );

  const directAccount = isDirectGoogleDriveAccount(syncStatus?.account)
    ? syncStatus.account
    : null;

  const gdirectEmail =
    draft.selectedGDirectAccount ??
    diagnostics?.gdirect.defaultAccount ??
    diagnostics?.gdirect.accounts[0] ??
    null;

  const activeGoogleAccount =
    draft.mode === 'gdirectMount'
      ? gdirectEmail
        ? { email: gdirectEmail, displayName: null, source: 'gdirect mount', storageUsedBytes: null, storageLimitBytes: null }
        : null
      : directAccount ??
        (gdirectEmail
          ? { email: gdirectEmail, displayName: null, source: 'gdirect', storageUsedBytes: null, storageLimitBytes: null }
          : null);

  const isUsingGDirectFallback =
    draft.mode === 'directAPIWithGDirect' && !directAccount && activeGoogleAccount != null;

  const triggerGoogleSignIn = () => {
    if (hasGoogleOAuthClient) {
      void signInGoogleDrive();
    } else {
      setShowOAuthModal(true);
    }
  };

  const openAddBackend = (mode: DriveTransportMode) => {
    const defaultName = mode === 'localOnly' ? '本地镜像文件夹' : backendModeLabel(mode);
    setEditingBackend({
      profile: createDefaultBackendProfile(mode, { name: defaultName }),
      isNew: true,
    });
  };

  const handleConfirmDeleteBackend = async () => {
    if (!pendingDeleteBackend || deletingBackend) return;
    setDeletingBackend(true);
    try {
      const removed = await removeBackend(pendingDeleteBackend.id);
      if (removed) {
        setPendingDeleteBackend(null);
      }
    } finally {
      setDeletingBackend(false);
    }
  };

  // State A: Local-only guidance (no cloud backends or extra mirror backends configured)
  if (draft.mode === 'localOnly' && !hasAnyCloudBackend && resolvedBackendsList.length <= 1) {
    return (
      <div data-testid="settings-pane-sync" className="flex flex-col gap-5">
        <SettingsSection title="云端同步服务">
          <SettingsRow
            title="当前素材库仅保存在本机"
            subtitle={`路径：${activeStorageLocationSummary(draft, diagnostics?.dataDir)} · 启用云同步可在多台设备间自动同步并支持团队共享`}
          >
            <SettingsButton variant="standard" onClick={() => setSettingsTab('library')}>
              管理素材库位置
            </SettingsButton>
          </SettingsRow>

          <SettingsCardDivider />

          <SettingsRow
            title="Google Drive 云端直连"
            subtitle="推荐 · 原始文件按可读目录保存在你的 Google Drive，支持共享协作与网页端直接拖入新素材"
          >
            <SettingsButton
              variant="accent"
              onClick={() => persistQuiet({ ...draft, mode: 'directAPIWithGDirect', backends: [] })}
            >
              启用 Google 同步
            </SettingsButton>
          </SettingsRow>

          <InlineGuideDisclosure title="开始前需要准备什么？（仅首次需 3 分钟配置凭据）">
            <SettingsGuideStep
              number="1"
              title="直连你自己的 Google Drive，不经任何第三方中转服务器"
              detail="因此首次登录前需要准备一份个人桌面端 OAuth 凭据（client_secret.json）。"
            />
            <SettingsGuideStep
              number="2"
              title="随时可在「设置 → 云同步」导入凭据或手动粘贴 Client ID"
              detail="启用 Google 同步后，可一键导入从 Google Cloud 下载的凭据文件并完成登录。"
            />
            <SettingsGuideStep
              number="3"
              title="想把已有本地素材一并迁上云盘？"
              detail="点击下方「更改或转移…」选择完整无损迁移，自动搬运全部文件夹、原图与情绪板。"
            />
          </InlineGuideDisclosure>

          <SettingsCardDivider />

          <SettingsRow
            title="iCloud Drive 云同步"
            subtitle={
              iCloudAvailability?.systemCloudDocsPath
                ? `已检测到本机 iCloud Drive（${iCloudAvailability.systemCloudDocsPath}），可与 macOS / iOS 无缝互通`
                : '通过 Windows 版 iCloud Drive 自动同步素材原件与情绪板，并与 macOS / iOS 无缝互通'
            }
          >
            <SettingsButton
              variant="standard"
              onClick={() =>
                persistQuiet({
                  ...draft,
                  mode: 'iCloudDrive',
                  iCloudFolderName: draft.iCloudFolderName || 'Charkle',
                  backends: [],
                })
              }
            >
              启用 iCloud Drive
            </SettingsButton>
          </SettingsRow>

          <SettingsCardDivider />

          <SettingsRow
            title="WebDAV 云盘"
            subtitle="兼容坚果云、Nextcloud、群晖 NAS、Alist 等任意标准 WebDAV 服务"
          >
            <SettingsButton variant="standard" onClick={() => setShowWebDAVModal(true)}>
              配置 WebDAV…
            </SettingsButton>
          </SettingsRow>

          <SettingsCardDivider />

          <SettingsRow
            title="无损迁移现有素材至云盘"
            subtitle="将当前本机素材、文件夹与情绪板完整搬迁至 Google Drive、iCloud Drive 或 WebDAV"
          >
            <SettingsButton variant="standard" onClick={() => setShowWizard(true)}>
              <ArrowSwap16Regular className="w-3.5 h-3.5 shrink-0" />
              更改或转移…
            </SettingsButton>
          </SettingsRow>
        </SettingsSection>

        <WebDAVEditorModal
          open={showWebDAVModal}
          onClose={() => setShowWebDAVModal(false)}
          initialConfig={draft}
        />
        <BackendProfileEditorModal
          open={editingBackend != null}
          onClose={() => setEditingBackend(null)}
          initialProfile={editingBackend?.profile ?? null}
          isNew={editingBackend?.isNew ?? false}
        />
        <StorageLocationWizardModal open={showWizard} onClose={() => setShowWizard(false)} />
      </div>
    );
  }

  // State B: Active Cloud Sync / Multi-Backend (Google Drive / iCloud Drive / gdirectMount / WebDAV)
  const sharedID = resolveSharedFolderID(draft.sharedFolderURLOrID);
  const trimmedShared = draft.sharedFolderURLOrID.trim();
  const effectiveWebdavUrl = (
    primaryWebDAVBackend?.webDAVServerURL || draft.webDAVServerURL
  ).trim();
  const effectiveWebdavUser = (
    primaryWebDAVBackend?.webDAVUsername || draft.webDAVUsername
  ).trim();
  const effectiveWebdavPath = (
    primaryWebDAVBackend?.webDAVRemotePath || draft.webDAVRemotePath || '/Charkle'
  ).trim();
  const webdavBackendStatus = primaryWebDAVBackend
    ? statusByBackendId.get(primaryWebDAVBackend.id)
    : undefined;
  const isWebDAVConnected =
    syncStatus?.account?.source === 'WebDAV' ||
    Boolean(webdavBackendStatus?.lastSyncedAt && !webdavBackendStatus.lastError);
  let webdavHost = effectiveWebdavUrl;
  try {
    webdavHost = new URL(effectiveWebdavUrl).host || webdavHost;
  } catch {
    // keep raw url
  }

  const iCloudEffectivePath =
    primaryICloudBackend?.iCloudCustomFolderPath.trim() ||
    (iCloudAvailability?.systemCloudDocsPath
      ? `${iCloudAvailability.systemCloudDocsPath}\\${primaryICloudBackend?.iCloudFolderName.trim() || 'Charkle'}`
      : null);
  const isICloudReady = Boolean(
    primaryICloudBackend?.iCloudCustomFolderPath.trim() ||
      iCloudAvailability?.systemCloudDocsPath ||
      iCloudAvailability?.isUbiquityContainerAvailable,
  );

  return (
    <div data-testid="settings-pane-sync" className="flex flex-col gap-5">
      {/* 1. Live Sync Status Section */}
      <SettingsSection title="同步状态">
        <div className="px-4 py-3.5 flex flex-col gap-2.5">
          <div className="flex items-center justify-between gap-3">
            <div className="flex items-center gap-3 min-w-0">
              {isSyncingNow ? (
                <ArrowSync16Regular className="w-4 h-4 text-[var(--accent)] animate-spin motion-reduce:animate-none shrink-0" />
              ) : (
                <span
                  style={{ backgroundColor: syncIndicatorColor(syncStatus) }}
                  className="h-2 w-2 rounded-full shrink-0"
                />
              )}

              <div className="min-w-0 flex flex-col gap-0.5">
                <div className="flex items-center gap-2">
                  <span className="text-[13px] font-medium text-[var(--text-primary)] truncate">
                    {isSyncingNow
                      ? localizedSyncPhaseTitle(syncStatus)
                      : syncIdleHeadline(syncStatus)}
                  </span>
                  {isSyncingNow && syncStatus?.progressFraction != null && (
                    <span className="text-[11px] charkle-mono font-semibold text-[var(--text-secondary)] charkle-tabular">
                      {Math.round(syncStatus.progressFraction * 100)}%
                    </span>
                  )}
                </div>
                <span
                  className={[
                    'text-[12px] leading-snug line-clamp-2',
                    syncStatus?.lastError && !isSyncingNow
                      ? 'text-[var(--settings-destructive)]'
                      : 'text-[var(--text-secondary)]',
                  ].join(' ')}
                >
                  {isSyncingNow
                    ? syncStatus?.currentDetail ||
                      `正在与 ${activeStorageLocationSummary(draft, diagnostics?.dataDir)} 同步…`
                    : syncStatus?.lastError ||
                      `目标：${activeStorageLocationSummary(draft, diagnostics?.dataDir)}`}
                </span>
              </div>
            </div>

            <SettingsButton
              variant="accent"
              loading={isSyncingNow}
              onClick={() => void syncNow()}
            >
              {isSyncingNow ? '同步中…' : '立即同步'}
            </SettingsButton>
          </div>

          {isSyncingNow && (
            <div className="h-1.5 w-full rounded-full bg-[var(--settings-subtle)] overflow-hidden">
              <div
                style={{
                  transform: `scaleX(${Math.max(0.12, Math.min(1, syncStatus?.progressFraction ?? 0.35))})`,
                }}
                className="h-full w-full origin-left rounded-full bg-[var(--accent)] transition-transform duration-200 motion-reduce:transition-none"
              />
            </div>
          )}

          <div className="flex flex-wrap items-center justify-between gap-2 text-[11.5px] text-[var(--text-secondary)]">
            <div className="flex items-center gap-3">
              <span className="inline-flex items-center gap-1">
                <Clock16Regular className="w-3 h-3 shrink-0" />
                {syncStatus?.lastSyncedAt
                  ? `上次同步：${relativeTimeText(syncStatus.lastSyncedAt)}`
                  : '尚未完成首次同步'}
              </span>
              {(syncStatus?.pendingOpCount ?? 0) > 0 && (
                <span className="inline-flex items-center gap-1 font-medium text-[var(--settings-warning)] charkle-tabular">
                  <ArrowCircleUp16Regular className="w-3 h-3 shrink-0" />
                  待上传 {syncStatus?.pendingOpCount} 项
                </span>
              )}
            </div>

            {lastSyncReport && (
              <span className="text-[11px] charkle-mono text-[var(--text-tertiary)] charkle-tabular">
                ↑ {lastSyncReport.uploadedOps}  ↓ {lastSyncReport.downloadedOps}  +
                {lastSyncReport.discoveredRemoteAssets} 新发现
              </span>
            )}
          </div>
        </div>
      </SettingsSection>

      {/* 1.5 Connected Multi-Backend Management Section */}
      <SettingsSection
        title="已连接的同步后端（支持同时连接多个）"
        data-testid="sync-backends-section"
      >
        {resolvedBackendsList.map((profile, idx) => {
          const st = statusByBackendId.get(profile.id);
          const isThisSyncing = syncingBackendId === profile.id;
          const displayName = profile.name?.trim() || backendModeLabel(profile.mode);
          const dotColor = st?.lastError
            ? 'var(--settings-destructive)'
            : isThisSyncing
              ? 'var(--settings-warning)'
              : st?.lastSyncedAt
                ? 'var(--settings-positive)'
                : 'var(--text-tertiary)';

          return (
            <React.Fragment key={profile.id}>
              {idx > 0 && <SettingsCardDivider />}
              <div
                data-testid="sync-backend-row"
                className="px-4 py-3 flex items-center justify-between gap-3"
              >
                <div className="flex items-center gap-2.5 min-w-0 flex-1">
                  <span
                    style={{ backgroundColor: dotColor }}
                    className="h-2 w-2 rounded-full shrink-0"
                  />
                  <div className="min-w-0 flex flex-col gap-0.5">
                    <div className="flex items-center gap-1.5 flex-wrap">
                      <span className="text-[13px] font-medium text-[var(--text-primary)] truncate">
                        {displayName}
                      </span>
                      <SettingsStatusBadge
                        text={profile.isPrimary ? '主后端' : '并行镜像'}
                        tone={profile.isPrimary ? 'positive' : 'neutral'}
                      />
                      {!profile.isEnabled && (
                        <SettingsStatusBadge text="已暂停" tone="warning" />
                      )}
                    </div>
                    <span
                      className={[
                        'text-[11.5px] leading-snug truncate',
                        st?.lastError
                          ? 'text-[var(--settings-destructive)]'
                          : 'text-[var(--text-secondary)]',
                      ].join(' ')}
                    >
                      {st?.lastError
                        ? st.lastError
                        : `${backendLocationSummary(profile)}${
                            st?.lastSyncedAt
                              ? ` · 上次同步 ${relativeTimeText(st.lastSyncedAt)}`
                              : ''
                          }`}
                    </span>
                  </div>
                </div>

                <div className="flex items-center gap-2 shrink-0">
                  <SettingsSwitch
                    checked={profile.isEnabled}
                    ariaLabel={`启用 ${displayName}`}
                    onChange={(enabled) => void setBackendEnabled(profile.id, enabled)}
                  />
                  <SettingsButton
                    variant="standard"
                    size="xs"
                    disabled={isBusy}
                    onClick={() => setEditingBackend({ profile, isNew: false })}
                  >
                    <Edit16Regular className="w-3.5 h-3.5 shrink-0" />
                    编辑
                  </SettingsButton>
                  {(resolvedBackendsList.length > 1 || profile.mode !== 'localOnly') && (
                    <button
                      type="button"
                      title={`删除 ${displayName}`}
                      aria-label={`删除 ${displayName}`}
                      data-testid="delete-sync-backend-btn"
                      disabled={isBusy}
                      onClick={() => setPendingDeleteBackend(profile)}
                      className="h-7 w-7 inline-flex items-center justify-center rounded-[var(--win-radius-control)] border border-[var(--win-stroke-control)] bg-[var(--win-control-fill)] text-[var(--text-secondary)] hover:text-[var(--settings-destructive)] hover:border-[var(--settings-destructive)]/40 hover:bg-[var(--settings-destructive)]/10 disabled:opacity-45 cursor-pointer"
                    >
                      <Delete16Regular className="w-3.5 h-3.5" />
                    </button>
                  )}
                  <DropdownMenu
                    align="end"
                    trigger={
                      <button
                        type="button"
                        aria-label={`更多操作 ${displayName}`}
                        disabled={isBusy}
                        className="h-7 w-7 inline-flex items-center justify-center rounded-[var(--win-radius-control)] border border-[var(--win-stroke-control)] bg-[var(--win-control-fill)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-45 cursor-pointer"
                      >
                        <MoreHorizontal16Regular className="w-4 h-4" />
                      </button>
                    }
                  >
                    <MenuItem
                      icon={<ArrowSync16Regular className="w-4 h-4" />}
                      onSelect={() => void syncBackend(profile.id)}
                    >
                      立即同步此后端
                    </MenuItem>
                    {!profile.isPrimary && (
                      <MenuItem
                        icon={<Star16Regular className="w-4 h-4" />}
                        onSelect={() => void setPrimaryBackend(profile.id)}
                      >
                        设为主后端
                      </MenuItem>
                    )}
                    {(resolvedBackendsList.length > 1 || profile.mode !== 'localOnly') && (
                      <>
                        <MenuSeparator />
                        <MenuItem
                          danger
                          icon={<Delete16Regular className="w-4 h-4" />}
                          onSelect={() => setPendingDeleteBackend(profile)}
                        >
                          删除此同步后端
                        </MenuItem>
                      </>
                    )}
                  </DropdownMenu>
                </div>
              </div>
            </React.Fragment>
          );
        })}

        <SettingsCardDivider />

        <SettingsRow
          title="添加并行同步后端"
          subtitle="同时镜像到 iCloud Drive、Google Drive、WebDAV 或本地目录，主/从后端独立追踪远端映射，互不覆盖"
        >
          <DropdownMenu
            align="end"
            trigger={
              <button
                type="button"
                data-testid="add-sync-backend-btn"
                disabled={isBusy}
                className="h-8 px-3 inline-flex items-center gap-1.5 rounded-[var(--win-radius-control)] border border-[var(--win-stroke-control)] bg-[var(--win-control-fill)] text-[12.5px] font-medium text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-45 cursor-pointer"
              >
                <Add16Regular className="w-3.5 h-3.5 shrink-0" />
                <span>添加同步后端…</span>
              </button>
            }
          >
            <MenuItem
              icon={<Cloud16Regular className="w-4 h-4" />}
              onSelect={() => openAddBackend('iCloudDrive')}
            >
              iCloud Drive
            </MenuItem>
            <MenuItem
              icon={<Cloud16Regular className="w-4 h-4" />}
              onSelect={() => openAddBackend('directAPIWithGDirect')}
            >
              Google Drive
            </MenuItem>
            <MenuItem
              icon={<Cloud16Regular className="w-4 h-4" />}
              onSelect={() => openAddBackend('webDAV')}
            >
              WebDAV 云盘
            </MenuItem>
            <MenuItem
              icon={<FolderOpen16Regular className="w-4 h-4" />}
              onSelect={() => openAddBackend('localOnly')}
            >
              本地镜像文件夹
            </MenuItem>
          </DropdownMenu>
        </SettingsRow>
      </SettingsSection>

      {/* 2A-iCloud. iCloud Drive Status Card */}
      {hasAnyICloudBackend && primaryICloudBackend && (
        <SettingsSection title="iCloud Drive 状态" data-testid="sync-icloud-status-section">
          <SettingsRow
            icon={<Cloud16Regular className="w-[18px] h-[18px] text-[var(--accent)]" />}
            title={
              <span className="inline-flex items-center gap-1.5">
                <span>{backendLocationSummary(primaryICloudBackend)}</span>
                <SettingsStatusBadge
                  text={isICloudReady ? '已就绪' : '待选择目录'}
                  tone={isICloudReady ? 'positive' : 'warning'}
                />
              </span>
            }
            subtitle={
              iCloudEffectivePath
                ? `同步路径：${iCloudEffectivePath}`
                : '请先安装并登录 Windows 版 iCloud，或点击右侧「编辑路径…」手动指定 iCloud Drive 目录'
            }
            subtitleTone={isICloudReady ? 'default' : 'warning'}
          >
            <SettingsButton
              variant="standard"
              loading={testingBackend}
              disabled={isBusy}
              onClick={async () => {
                const res = await testBackendConnection(primaryICloudBackend, null);
                setICloudTestResult({ ok: res.ok, text: res.message });
              }}
            >
              测试 iCloud
            </SettingsButton>
            <SettingsButton
              variant="standard"
              disabled={isBusy}
              onClick={() =>
                setEditingBackend({ profile: primaryICloudBackend, isNew: false })
              }
            >
              编辑路径…
            </SettingsButton>
          </SettingsRow>

          {iCloudTestResult && (
            <div
              className={[
                'mx-4 mb-3 rounded-[var(--win-radius-control)] px-3 py-2 text-[12px] border',
                iCloudTestResult.ok
                  ? 'bg-[var(--settings-positive)]/10 border-[var(--settings-positive)]/25 text-[var(--text-primary)]'
                  : 'bg-[var(--settings-destructive)]/10 border-[var(--settings-destructive)]/25 text-[var(--settings-destructive)]',
              ].join(' ')}
            >
              {iCloudTestResult.text}
            </div>
          )}

          <InlineGuideDisclosure title="Windows 版 iCloud Drive 如何与 macOS / iOS 互通？">
            <SettingsGuideStep
              number="1"
              title="从 Microsoft Store 安装并登录「iCloud（Windows 版）」并开启 iCloud 云盘"
              detail="Charkle 会自动检测 %USERPROFILE%\\iCloudDrive 目录；如果你将 iCloud Drive 移至其他盘符，可点击「编辑路径…」手动指定。"
            />
            <SettingsGuideStep
              number="2"
              title="与 macOS / iOS 共享完全一致的可读目录与 .charkle 增量日志"
              detail="也可与 Google Drive 或 WebDAV 同时启用，在多台苹果与 Windows 设备间保持零冲突双向同步。"
            />
          </InlineGuideDisclosure>
        </SettingsSection>
      )}

      {/* 2B. Google Drive Account & Shared Collaboration */}
      {hasAnyGoogleBackend && (
        <>
          <SettingsSection title="Google Drive 账号">
            {draft.mode === 'gdirectMount' ? (
              <SettingsRow
                title={gdirectEmail ?? '当前处于本地挂载盘模式'}
                subtitle={
                  diagnostics?.gdirect.isMountActive
                    ? `已挂载至 ${draft.mountPath}（如需切回免挂载高速直连，可随时切换）`
                    : '当前挂载路径未就绪，可在「高级与关于」检查挂载目录或切回标准直连'
                }
                subtitleTone={diagnostics?.gdirect.isMountActive ? 'positive' : 'warning'}
              >
                <SettingsButton
                  variant="standard"
                  onClick={() => persistQuiet({ ...draft, mode: 'directAPIWithGDirect' })}
                >
                  切回标准直连
                </SettingsButton>
                <SettingsButton
                  variant="standard"
                  onClick={() => setSettingsTab('advancedAbout')}
                >
                  挂载管理
                </SettingsButton>
              </SettingsRow>
            ) : (
              <div>
                <div className="px-4 py-3.5 flex items-center justify-between gap-3">
                  <div className="flex items-center gap-3 min-w-0">
                    <span className="h-[38px] w-[38px] rounded-full bg-[var(--settings-subtle)] inline-flex items-center justify-center shrink-0">
                      {activeGoogleAccount ? (
                        <PersonAvailable16Regular className="w-5 h-5 text-[var(--settings-positive)]" />
                      ) : (
                        <PersonCircle16Regular className="w-5 h-5 text-[var(--text-secondary)]" />
                      )}
                    </span>

                    <div className="min-w-0 flex flex-col gap-0.5">
                      <div className="flex items-center gap-1.5">
                        <span className="text-[13px] font-semibold text-[var(--text-primary)] truncate">
                          {activeGoogleAccount?.displayName ||
                            activeGoogleAccount?.email ||
                            '未登录 Google 账号'}
                        </span>
                        {directAccount && <SettingsStatusBadge text="已直连" tone="positive" />}
                        {isUsingGDirectFallback && (
                          <SettingsStatusBadge text="gdirect 兜底" tone="warning" />
                        )}
                      </div>

                      <span className="text-[12px] text-[var(--text-secondary)] leading-snug">
                        {activeGoogleAccount?.displayName
                          ? activeGoogleAccount.email
                          : isUsingGDirectFallback
                            ? '当前暂用本机 gdirect 兜底，独立登录 Google 账号后可启用免挂载高速直连'
                            : !hasGoogleOAuthClient
                              ? hasGDirect
                                ? '检测到本机 gdirect，配置桌面端凭据后即可开启免挂载高速直连'
                                : '首次登录需配置一次 Google 桌面端凭据，完成后自动开启直连同步'
                              : '登录 Google 账号后，素材与情绪板将自动直连同步'}
                      </span>
                    </div>
                  </div>

                  <div className="flex items-center gap-2 shrink-0">
                    {directAccount ? (
                      <>
                        <SettingsButton
                          variant="standard"
                          disabled={isBusy}
                          onClick={triggerGoogleSignIn}
                        >
                          切换账号
                        </SettingsButton>
                        <SettingsButton
                          variant="danger"
                          disabled={isBusy}
                          onClick={() => void signOutGoogleDrive()}
                        >
                          退出
                        </SettingsButton>
                      </>
                    ) : (
                      <>
                        {hasGoogleOAuthClient && (
                          <SettingsButton
                            variant="standard"
                            disabled={isBusy}
                            onClick={() => setShowOAuthModal(true)}
                          >
                            管理凭据…
                          </SettingsButton>
                        )}
                        <SettingsButton
                          variant="standard"
                          loading={signingInGoogle}
                          onClick={triggerGoogleSignIn}
                        >
                          {hasGoogleOAuthClient ? '使用 Google 登录' : '配置凭据并登录'}
                        </SettingsButton>
                      </>
                    )}
                  </div>
                </div>

                {activeGoogleAccount?.storageUsedBytes != null &&
                  activeGoogleAccount?.storageLimitBytes != null &&
                  activeGoogleAccount.storageLimitBytes > 0 && (
                    <div className="px-4 pb-3 flex flex-col gap-1">
                      <div className="flex items-center justify-between text-[11.5px] text-[var(--text-secondary)] charkle-tabular">
                        <span>Google Drive 云端空间</span>
                        <span>
                          {formatBytes(activeGoogleAccount.storageUsedBytes)} /{' '}
                          {formatBytes(activeGoogleAccount.storageLimitBytes)}
                        </span>
                      </div>
                      <div className="h-1.5 w-full rounded-full bg-[var(--settings-subtle)] overflow-hidden">
                        <div
                          style={{
                            transform: `scaleX(${Math.max(0, Math.min(1, activeGoogleAccount.storageUsedBytes / activeGoogleAccount.storageLimitBytes))})`,
                          }}
                          className="h-full w-full origin-left rounded-full bg-[var(--accent)] transition-transform duration-200 motion-reduce:transition-none"
                        />
                      </div>
                    </div>
                  )}

                {!hasGoogleOAuthClient && !directAccount && (
                  <InlineGuideDisclosure title="为什么首次登录需要配置一次凭据？">
                    <SettingsGuideStep
                      number="1"
                      title="你的素材直连个人 Google Drive，零中转"
                      detail="Charkle 不经过云端代理服务器，所有原图和情绪板直接读写你自己的网盘。"
                    />
                    <SettingsGuideStep
                      number="2"
                      title="按教程 3 分钟创建一次桌面端 Client ID 即可长期使用"
                      detail="点击「配置凭据并登录」即可打开教程链接，支持直接导入下载的 client_secret.json。"
                    />
                  </InlineGuideDisclosure>
                )}
              </div>
            )}

            <SettingsCardDivider />

            <SettingsRow
              title="云端保存路径"
              subtitle={
                sharedID
                  ? '当前已绑定下方共享协作目录；清除后将恢复使用此路径'
                  : '支持单级目录（Charkle）或多级路径（Design/Charkle）'
              }
            >
              <SettingsInput
                type="text"
                value={draft.rootFolderName}
                disabled={Boolean(sharedID)}
                onChange={(e) => setDraft({ ...draft, rootFolderName: e.target.value })}
                onBlur={() => persistQuiet(draft)}
                onKeyDown={(e) => {
                  if (e.key === 'Enter') persistQuiet(draft);
                }}
                placeholder="Charkle"
                className="w-[210px]"
              />
            </SettingsRow>
          </SettingsSection>

          <SettingsSection title="团队共享协作（可选）">
            <div className="px-4 py-3.5 flex flex-col gap-2.5">
              <div className="flex flex-col gap-0.5">
                <span className="text-[13px] font-medium text-[var(--text-primary)]">
                  共享协作目录
                </span>
                {sharedID ? (
                  <span className="text-[12px] text-[var(--settings-positive)]">
                    已启用协作模式（目录 ID：{sharedID.slice(0, 12)}…）
                  </span>
                ) : trimmedShared ? (
                  <span className="text-[12px] text-[var(--settings-warning)]">
                    链接或 ID 格式无效，请检查是否包含 /folders/…
                  </span>
                ) : (
                  <span className="text-[12px] text-[var(--text-secondary)]">
                    粘贴 Google Drive「与我共享」目录链接或 ID，多人可共同整理与浏览
                  </span>
                )}
              </div>

              <div className="flex items-center gap-2">
                <SettingsInput
                  type="text"
                  value={draft.sharedFolderURLOrID}
                  onChange={(e) => setDraft({ ...draft, sharedFolderURLOrID: e.target.value })}
                  onBlur={() => persistQuiet(draft)}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter') persistQuiet(draft);
                  }}
                  placeholder="https://drive.google.com/drive/folders/… 或目录 ID"
                  className="flex-1"
                />
                {trimmedShared && (
                  <SettingsButton
                    variant="standard"
                    onClick={() => persistQuiet({ ...draft, sharedFolderURLOrID: '' })}
                  >
                    清除
                  </SettingsButton>
                )}
              </div>
            </div>

            <InlineGuideDisclosure title="如何与团队成员共享同一个素材库">
              <SettingsGuideStep
                number="1"
                title="在 Google Drive 网页端将 Charkle 文件夹共享给协作者（编辑者权限）"
              />
              <SettingsGuideStep
                number="2"
                title="协作者登录 Charkle 后，直接粘贴共享目录链接或 ID"
                detail="所有成员对标签、文件夹与情绪板的编辑都会通过增量日志安全合并，互不覆盖。"
              />
            </InlineGuideDisclosure>
          </SettingsSection>
        </>
      )}

      {/* 2C. WebDAV Account Section */}
      {hasAnyWebDAVBackend && (
        <SettingsSection title="WebDAV 服务">
          <SettingsRow
            title={webdavHost || '尚未配置 WebDAV 服务器'}
            subtitle={
              webdavHost
                ? `账号：${effectiveWebdavUser || '未填写'} · 路径：${effectiveWebdavPath || '/Charkle'}`
                : '支持坚果云、Nextcloud、群晖 NAS、Alist 等标准 WebDAV 服务'
            }
            subtitleTone={isWebDAVConnected ? 'positive' : 'default'}
          >
            <SettingsButton
              variant="standard"
              loading={testingWebdav || testingBackend}
              disabled={!effectiveWebdavUrl || isBusy}
              onClick={() => {
                if (primaryWebDAVBackend && draft.mode !== 'webDAV') {
                  void testBackendConnection(primaryWebDAVBackend, null);
                } else {
                  void testWebdavConnection(draft, null);
                }
              }}
            >
              测试连接
            </SettingsButton>
            <SettingsButton
              variant="standard"
              onClick={() => {
                if (primaryWebDAVBackend && draft.mode !== 'webDAV') {
                  setEditingBackend({ profile: primaryWebDAVBackend, isNew: false });
                } else {
                  setShowWebDAVModal(true);
                }
              }}
            >
              编辑配置…
            </SettingsButton>
          </SettingsRow>

          <InlineGuideDisclosure title="坚果云 / 群晖 NAS 如何获取应用密码">
            <SettingsGuideStep
              number="1"
              title="坚果云用户请使用「第三方应用管理」生成的专用密码"
              detail="服务器地址一般为 https://dav.jianguoyun.com/dav/，不要直接使用网页登录密码。"
            />
            <SettingsGuideStep
              number="2"
              title="密码仅加密保存于 Windows 凭据管理器"
              detail="不会明文写入任何配置文件。"
            />
          </InlineGuideDisclosure>
        </SettingsSection>
      )}

      {/* 3. Sync Preferences */}
      <SettingsSection title="同步偏好">
        <SettingsRow
          title="自动同步间隔"
          subtitle="应用运行期间在后台静默检查云端变更与待上传项；回到窗口时按冷却时间自动补齐"
        >
          <CustomSelect
            ariaLabel="自动同步间隔"
            size="sm"
            className="min-w-[136px]"
            disabled={isBusy}
            value={String(Math.max(0, Math.round(draft.autoSyncIntervalSeconds ?? 120)))}
            options={(() => {
              const current = Math.max(0, Math.round(draft.autoSyncIntervalSeconds ?? 120));
              const options = AUTO_SYNC_INTERVAL_OPTIONS.map((opt) => ({
                value: String(opt.value),
                label: opt.label,
              }));
              if (!AUTO_SYNC_INTERVAL_OPTIONS.some((opt) => opt.value === current)) {
                options.unshift({
                  value: String(current),
                  label: `每 ${current} 秒`,
                });
              }
              return options;
            })()}
            onChange={(val) => {
              const parsed = Number(val);
              if (!Number.isFinite(parsed) || parsed < 0) return;
              persistQuiet({ ...draft, autoSyncIntervalSeconds: Math.round(parsed) });
            }}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="同步轻量化预览图"
          subtitle="切换其他电脑时秒看完整画廊，无需等待下载原始大文件"
        >
          <SettingsSwitch
            checked={draft.syncThumbnails}
            ariaLabel="同步轻量化预览图"
            onChange={(syncThumbnails) => persistQuiet({ ...draft, syncThumbnails })}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="同步智能搜索索引"
          subtitle="在多台设备间共享搜索索引，保持一致的搜图与情绪板推荐体验"
        >
          <SettingsSwitch
            checked={draft.syncEmbeddings}
            ariaLabel="同步智能搜索索引"
            onChange={(syncEmbeddings) => persistQuiet({ ...draft, syncEmbeddings })}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="切换或无损迁移存储位置"
          subtitle="随时在 Google Drive、iCloud Drive、WebDAV 与纯本地文件夹之间安全搬家"
        >
          <SettingsButton variant="standard" onClick={() => setShowWizard(true)}>
            <ArrowSwap16Regular className="w-3.5 h-3.5 shrink-0" />
            更改或转移…
          </SettingsButton>
        </SettingsRow>
      </SettingsSection>

      {lastMigrationReport && (
        <div
          data-testid="storage-migration-report"
          className="rounded-[var(--win-radius-card)] bg-[var(--settings-positive)]/10 border border-[var(--settings-positive)]/25 p-3 text-[12px] text-[var(--text-primary)] flex items-center gap-2"
        >
          <CheckmarkCircle16Filled className="w-4 h-4 text-[var(--settings-positive)] shrink-0" />
          <span>
            已完成无损存储迁移：{lastMigrationReport.migratedAssets} 项素材、
            {lastMigrationReport.migratedFolders} 个文件夹、{lastMigrationReport.migratedBoards}{' '}
            块情绪板已迁移至 {lastMigrationReport.targetLocation}。
          </span>
        </div>
      )}

      <GoogleOAuthSetupModal
        open={showOAuthModal}
        onClose={() => setShowOAuthModal(false)}
        autoSignInAfterSave
      />
      <WebDAVEditorModal
        open={showWebDAVModal}
        onClose={() => setShowWebDAVModal(false)}
        initialConfig={draft}
      />
      <BackendProfileEditorModal
        open={editingBackend != null}
        onClose={() => setEditingBackend(null)}
        initialProfile={editingBackend?.profile ?? null}
        isNew={editingBackend?.isNew ?? false}
        onRequestDelete={
          editingBackend &&
          !editingBackend.isNew &&
          (resolvedBackendsList.length > 1 || editingBackend.profile.mode !== 'localOnly')
            ? (profile) => setPendingDeleteBackend(profile)
            : undefined
        }
      />
      <SettingsSubModal
        open={pendingDeleteBackend != null}
        onClose={() => {
          if (!deletingBackend) setPendingDeleteBackend(null);
        }}
        title="删除同步后端"
        subtitle={
          pendingDeleteBackend
            ? `确认移除「${pendingDeleteBackend.name?.trim() || backendModeLabel(pendingDeleteBackend.mode)}」？`
            : undefined
        }
        width="sm"
        footer={
          <>
            <SettingsButton
              variant="standard"
              disabled={deletingBackend}
              onClick={() => setPendingDeleteBackend(null)}
            >
              取消
            </SettingsButton>
            <SettingsButton
              variant="danger"
              loading={deletingBackend}
              data-testid="confirm-delete-sync-backend-btn"
              onClick={() => void handleConfirmDeleteBackend()}
            >
              {deletingBackend ? '删除中…' : '确认删除'}
            </SettingsButton>
          </>
        }
      >
        {pendingDeleteBackend && (
          <div
            data-testid="delete-sync-backend-modal"
            className="text-[12.5px] leading-relaxed text-[var(--text-secondary)] flex flex-col gap-2"
          >
            {resolvedBackendsList.length <= 1 ? (
              <p>
                这是当前最后一个云同步后端。删除后将断开与「
                <span className="font-medium text-[var(--text-primary)]">
                  {backendLocationSummary(pendingDeleteBackend)}
                </span>
                」的同步连接，并切回纯本地模式。
              </p>
            ) : (
              <p>
                移除后将停止向「
                <span className="font-medium text-[var(--text-primary)]">
                  {backendLocationSummary(pendingDeleteBackend)}
                </span>
                」同步。
                {pendingDeleteBackend.isPrimary
                  ? '当前主后端移除后，系统将自动由剩余后端接管主后端。'
                  : ''}
              </p>
            )}
            <p className="text-[12px] text-[var(--text-tertiary)]">
              本机素材库与云端已保存的文件均不会被删除，随时可重新添加连接。
            </p>
          </div>
        )}
      </SettingsSubModal>
      <StorageLocationWizardModal open={showWizard} onClose={() => setShowWizard(false)} />
    </div>
  );
};
