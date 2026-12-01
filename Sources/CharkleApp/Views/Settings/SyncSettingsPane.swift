import CharkleCore
import SwiftUI

/// Tab 3: 云同步 (Sync) — Status-first cloud account & sync controls for Google Drive and WebDAV,
/// team shared folder collaboration, and sync preferences. Low-level `gdirect` internals live in Tab 9.
public struct SyncSettingsPane: View {
    @Environment(\.colorScheme) private var colorScheme

    public let coordinator: AppCoordinatorStore
    public let syncAndAI: SyncAndAIStore

    @State private var draftConfig: DriveSyncConfig = DriveSyncConfig()
    @State private var didLoadDraft: Bool = false

    @State private var showOAuthSetupSheet: Bool = false
    @State private var showWebDAVConfigSheet: Bool = false
    @State private var webDAVDraftURL: String = ""
    @State private var webDAVDraftUsername: String = ""
    @State private var webDAVDraftRemotePath: String = "/Charkle"
    @State private var webDAVPasswordInput: String = ""
    @State private var editingBackend: SyncBackendProfile? = nil
    @State private var isCreatingNewBackend: Bool = false
    @State private var backendWebDAVPasswordDraft: String = ""
    @FocusState private var isRootFolderFieldFocused: Bool
    @FocusState private var isSharedFolderFieldFocused: Bool

    public init(coordinator: AppCoordinatorStore, syncAndAI: SyncAndAIStore) {
        self.coordinator = coordinator
        self.syncAndAI = syncAndAI
    }

    private var hasGoogleBackend: Bool {
        draftConfig.resolvedBackends.contains { $0.mode == .directAPIWithGDirect || $0.mode == .gdirectMount }
    }

    private var hasICloudBackend: Bool {
        draftConfig.resolvedBackends.contains { $0.mode == .iCloudDrive }
    }

    private var hasWebDAVBackend: Bool {
        draftConfig.resolvedBackends.contains { $0.mode == .webDAV }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if draftConfig.enabledCloudBackends.isEmpty && draftConfig.resolvedBackends.count <= 1 && draftConfig.mode == .localOnly {
                localOnboardingSection
            } else {
                liveSyncStatusSection
                connectedBackendsSection

                if hasGoogleBackend {
                    googleDriveAccountSection
                    googleSharedCollaborationSection
                }
                if hasICloudBackend {
                    iCloudDriveInfoSection
                }
                if hasWebDAVBackend && draftConfig.resolvedBackends.count == 1 {
                    webDAVAccountSection
                }

                syncPreferencesSection
            }
        }
        .onAppear {
            draftConfig = syncAndAI.syncConfig
            didLoadDraft = true
        }
        .onChange(of: syncAndAI.syncConfig) { _, latest in
            var merged = latest
            if isRootFolderFieldFocused {
                merged.rootFolderName = draftConfig.rootFolderName
            }
            if isSharedFolderFieldFocused {
                merged.sharedFolderURLOrID = draftConfig.sharedFolderURLOrID
            }
            draftConfig = merged
        }
        .sheet(isPresented: $showOAuthSetupSheet) {
            GoogleOAuthSetupSheet(syncAndAI: syncAndAI, autoSignInAfterSave: true)
        }
        .sheet(isPresented: $showWebDAVConfigSheet) {
            webDAVEditorSheet
        }
        .sheet(item: $editingBackend) { profile in
            backendProfileEditorSheet(initial: profile)
        }
    }

    // MARK: - State A: Local-Only Guidance

    private var localOnboardingSection: some View {
        SettingsSection("云同步") {
            SettingsRow(
                title: "仅本地存储",
                subtitle: draftConfig.localLibraryPath
            ) {
                Button("存储设置") {
                    coordinator.selectedSettingsTab = .library
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .fixedSize()
            }

            SettingsCardDivider()

            SettingsRow(
                title: "Google Drive"
            ) {
                Button("启用") {
                    draftConfig.mode = .directAPIWithGDirect
                    persistIfReady()
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .fixedSize()
            }

            SettingsCardDivider()

            SettingsRow(
                title: "iCloud Drive"
            ) {
                Button("启用") {
                    draftConfig.mode = .iCloudDrive
                    draftConfig.backends = [
                        SyncBackendProfile(
                            id: SyncBackendProfile.legacyPrimaryID,
                            name: "iCloud Drive",
                            mode: .iCloudDrive,
                            isEnabled: true,
                            isPrimary: true,
                            iCloudFolderName: draftConfig.iCloudFolderName
                        )
                    ]
                    draftConfig.synchronizePrimaryFields()
                    persistIfReady()
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .fixedSize()
            }

            SettingsCardDivider()

            SettingsRow(
                title: "WebDAV"
            ) {
                Button("配置…") {
                    openWebDAVEditor()
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .fixedSize()
            }
        }
    }

    // MARK: - Multi-Backend Simultaneous Connections Section

    private var connectedBackendsSection: some View {
        let profiles = draftConfig.resolvedBackends
        let statusByID = Dictionary(uniqueKeysWithValues: syncAndAI.syncStatus.backendStatuses.map { ($0.backendID, $0) })

        return SettingsSection("同步后端") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(profiles.enumerated()), id: \.element.id) { idx, profile in
                    if idx > 0 {
                        SettingsCardDivider()
                    }
                    backendRow(profile: profile, status: statusByID[profile.id], totalCount: profiles.count)
                }

                SettingsCardDivider()

                HStack(spacing: 10) {
                    Menu {
                        Button("iCloud Drive", systemImage: "icloud") {
                            openNewBackendSheet(mode: .iCloudDrive)
                        }
                        Button("Google Drive", systemImage: "externaldrive.badge.icloud") {
                            openNewBackendSheet(mode: .directAPIWithGDirect)
                        }
                        Button("WebDAV", systemImage: "server.rack") {
                            openNewBackendSheet(mode: .webDAV)
                        }
                        Button("本地镜像", systemImage: "folder") {
                            openNewBackendSheet(mode: .localOnly)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(CharkleTheme.accent(for: colorScheme, source: coordinator.accentSource))
                            Text("添加后端…")
                                .font(CharkleTheme.text(.body, weight: .semibold))
                            CharkleDropdownChevron(size: 8.5)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(CharkleButtonStyle(.standard, size: .sm))
                    .menuIndicator(.hidden)
                    .fixedSize()

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func backendRow(profile: SyncBackendProfile, status: SyncBackendStatus?, totalCount: Int) -> some View {
        let isBusy = syncAndAI.isBusy || (status?.isSyncing == true)
        let dotColor: Color = {
            if !profile.isEnabled { return .secondary.opacity(0.45) }
            if let status {
                if case .error = status.phase { return SettingsPalette.destructiveInk(for: colorScheme) }
                if status.isSyncing { return SettingsPalette.warningInk(for: colorScheme) }
                if status.lastSyncedAt != nil { return SettingsPalette.positiveInk(for: colorScheme) }
            }
            return .secondary
        }()
        let subtitle: String = {
            if !profile.isEnabled { return "已暂停：\(profile.locationSummary)" }
            if let err = status?.lastError, !err.isEmpty { return "异常：\(err)" }
            if let syncedAt = status?.lastSyncedAt {
                return "\(profile.locationSummary)（上次同步 \(SettingsHelpers.relativeTimeText(syncedAt))）"
            }
            return profile.locationSummary
        }()

        return HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                    .fill(SettingsPalette.subtleFill(for: colorScheme))
                    .frame(width: 34, height: 34)
                Image(systemName: backendSymbol(for: profile.mode))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(profile.isEnabled ? .primary : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(dotColor).frame(width: 7, height: 7)
                    Text(profile.name)
                        .font(CharkleTheme.text(.body, weight: .semibold))
                    if profile.isPrimary {
                        SettingsStatusBadge("主后端", tint: SettingsPalette.positiveInk(for: colorScheme))
                    } else {
                        SettingsStatusBadge("镜像", tint: .secondary)
                    }
                }
                Text(subtitle)
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(status?.lastError != nil ? SettingsPalette.destructiveInk(for: colorScheme) : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Toggle("", isOn: Binding(
                get: { profile.isEnabled },
                set: { enabled in
                    Task { await syncAndAI.setBackendEnabled(id: profile.id, enabled: enabled) }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)

            Button("编辑") {
                isCreatingNewBackend = false
                backendWebDAVPasswordDraft = ""
                editingBackend = profile
            }
            .buttonStyle(SettingsSecondaryButtonStyle())
            .fixedSize()

            Menu {
                Button("立即同步", systemImage: "arrow.triangle.2.circlepath") {
                    Task { _ = await syncAndAI.syncBackend(id: profile.id) }
                }
                .disabled(!profile.isEnabled || isBusy)

                if !profile.isPrimary {
                    Button("设为主后端", systemImage: "star") {
                        Task { await syncAndAI.setPrimaryBackend(id: profile.id) }
                    }
                }

                if totalCount > 1 {
                    Divider()
                    Button("移除", systemImage: "trash", role: .destructive) {
                        Task { await syncAndAI.removeBackend(id: profile.id) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("更多操作")
            .menuStyle(.button)
            .buttonStyle(CharkleMenuTriggerButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var iCloudDriveInfoSection: some View {
        let avail = syncAndAI.iCloudAvailability
        return SettingsSection("iCloud Drive") {
            SettingsRow(
                title: avail.hasAutomaticPath ? "iCloud Drive 已就绪" : "未开启 iCloud Drive",
                subtitle: avail.systemCloudDocsPath
                    ?? avail.ubiquityDocumentsPath
                    ?? "请在系统设置开启 iCloud 云盘"
            ) {
                if let primaryICloud = draftConfig.resolvedBackends.first(where: { $0.mode == .iCloudDrive }) {
                    Button("测试连接") {
                        Task { _ = await syncAndAI.testBackendConnection(primaryICloud) }
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                    .disabled(syncAndAI.isBusy)
                }
            }
        }
    }

    private func backendProfileEditorSheet(initial: SyncBackendProfile) -> some View {
        DesktopBackendEditorSheetView(
            initial: initial,
            isNew: isCreatingNewBackend,
            syncAndAI: syncAndAI,
            onDismiss: { editingBackend = nil }
        )
    }

    private func openNewBackendSheet(mode: DriveTransportMode) {
        isCreatingNewBackend = true
        backendWebDAVPasswordDraft = ""
        let count = draftConfig.resolvedBackends.filter { $0.mode == mode }.count
        let defaultName = count == 0 ? mode.localizedLabel : "\(mode.localizedLabel) \(count + 1)"
        editingBackend = SyncBackendProfile(
            name: defaultName,
            mode: mode,
            isEnabled: true,
            isPrimary: false
        )
    }

    private func backendSymbol(for mode: DriveTransportMode) -> String {
        switch mode {
        case .iCloudDrive: "icloud"
        case .directAPIWithGDirect: "externaldrive.badge.icloud"
        case .gdirectMount: "externaldrive.connected.to.line.below"
        case .webDAV: "server.rack"
        case .localOnly: "folder"
        }
    }

    // MARK: - Live Sync Progress Section

    private var liveSyncStatusSection: some View {
        let status = syncAndAI.syncStatus
        let isSyncing = status.isSyncing || syncAndAI.isBusy
        let percentText = status.progressFraction.map { "\(Int(($0 * 100).rounded()))%" }

        return SettingsSection("同步状态") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    if isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Circle()
                            .fill(syncIndicatorColor(status))
                            .frame(width: 8, height: 8)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(isSyncing ? status.localizedPhaseTitle : syncIdleHeadline(status))
                                .font(CharkleTheme.text(.body, weight: .medium))
                            if isSyncing, let percentText {
                                Text(percentText)
                                    .font(CharkleTheme.text(.caption, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(syncSubheadline(status: status, isSyncing: isSyncing))
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(status.lastError != nil && !isSyncing ? SettingsPalette.destructiveInk(for: colorScheme) : .secondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 10)

                    Button {
                        let snapshot = draftConfig
                        Task {
                            if snapshot != syncAndAI.syncConfig {
                                await syncAndAI.saveSyncConfig(snapshot, quiet: true)
                            }
                            _ = await syncAndAI.syncNow()
                        }
                    } label: {
                        Text(isSyncing ? "同步中…" : "立即同步")
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .fixedSize()
                    .disabled(isSyncing)
                }

                if isSyncing {
                    if let fraction = status.progressFraction {
                        ProgressView(value: min(1.0, max(0.0, fraction)))
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }

                HStack(spacing: 12) {
                    Label(
                        status.lastSyncedAt.map { "上次同步：\(SettingsHelpers.relativeTimeText($0))" } ?? "尚未完成首次同步",
                        systemImage: "clock"
                    )
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.secondary)

                    if status.pendingOpCount > 0 {
                        Label("待上传 \(status.pendingOpCount) 项", systemImage: "arrow.up.circle")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(SettingsPalette.warningInk(for: colorScheme))
                            .monospacedDigit()
                    }

                    Spacer()

                    if let report = syncAndAI.lastSyncReport {
                        Text("↑ \(report.uploadedOps)  ↓ \(report.downloadedOps)  +\(report.discoveredRemoteAssets) 新发现")
                            .font(CharkleTheme.text(.caption))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    // MARK: - Google Drive Account Section

    private var googleDriveAccountSection: some View {
        let snap = syncAndAI.gdirectSnapshot
        let isMountMode = draftConfig.mode == .gdirectMount
        let gdirectEmail = draftConfig.selectedGDirectAccount ?? snap.defaultAccount ?? snap.accounts.first
        let directAccount: DriveAccountInfo? = {
            guard let acc = syncAndAI.syncStatus.account,
                  acc.source != "WebDAV",
                  acc.source != "本地文件夹",
                  acc.source != "gdirect",
                  acc.source != "gdirect mount" else { return nil }
            return acc
        }()
        let activeAccount: DriveAccountInfo? = {
            if isMountMode {
                return gdirectEmail.map { DriveAccountInfo(email: $0, displayName: nil, source: "gdirect mount") }
            }
            return directAccount
                ?? gdirectEmail.map { DriveAccountInfo(email: $0, displayName: nil, source: "gdirect") }
        }()
        let isUsingGDirectFallback = !isMountMode && directAccount == nil && activeAccount != nil

        return SettingsSection("Google Drive 账号") {
            if isMountMode {
                SettingsRow(
                    title: gdirectEmail ?? "本地挂载模式",
                    subtitle: snap.isMountActive ? draftConfig.mountPath : "挂载卷未激活",
                    subtitleColor: snap.isMountActive
                        ? SettingsPalette.positiveInk(for: colorScheme)
                        : SettingsPalette.warningInk(for: colorScheme)
                ) {
                    HStack(spacing: 8) {
                        Button("切回直连") {
                            draftConfig.mode = .directAPIWithGDirect
                            persistIfReady()
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()

                        Button("挂载管理") {
                            coordinator.selectedSettingsTab = .advancedAbout
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(SettingsPalette.subtleFill(for: colorScheme))
                                .frame(width: 38, height: 38)
                            Image(systemName: activeAccount != nil ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(activeAccount != nil ? SettingsPalette.positiveInk(for: colorScheme) : .secondary)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(activeAccount?.displayName ?? activeAccount?.email ?? "未登录 Google 账号")
                                    .font(CharkleTheme.text(.body, weight: .semibold))
                                if directAccount != nil {
                                    SettingsStatusBadge("已连接", tint: SettingsPalette.positiveInk(for: colorScheme))
                                } else if isUsingGDirectFallback {
                                    SettingsStatusBadge("备用通道", tint: SettingsPalette.warningInk(for: colorScheme))
                                }
                            }

                            if let account = activeAccount, let name = account.displayName, !name.isEmpty {
                                Text(account.email)
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                            } else if let hint = googleAccountHint(
                                hasOAuth: syncAndAI.hasGoogleOAuthClient,
                                hasGDirect: snap.cliPath != nil,
                                isFallback: isUsingGDirectFallback
                            ) {
                                Text(hint)
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer(minLength: 8)

                        if directAccount != nil {
                            HStack(spacing: 8) {
                                Button("切换账号") {
                                    triggerGoogleSignIn()
                                }
                                .buttonStyle(SettingsSecondaryButtonStyle())
                                .fixedSize()
                                .disabled(syncAndAI.isBusy)

                                Button("断开连接") {
                                    Task { await syncAndAI.signOutGoogleDrive() }
                                }
                                .buttonStyle(SettingsDestructiveButtonStyle())
                                .fixedSize()
                                .disabled(syncAndAI.isBusy)
                            }
                        } else if !syncAndAI.hasGoogleOAuthClient && snap.cliPath != nil {
                            HStack(spacing: 8) {
                                Button("导入并登录") {
                                    Task {
                                        if await syncAndAI.importGoogleOAuthFromGDirect() {
                                            _ = await syncAndAI.signInGoogleDrive()
                                        }
                                    }
                                }
                                .buttonStyle(SettingsSecondaryButtonStyle())
                                .fixedSize()
                                .disabled(syncAndAI.isBusy)

                                Button("配置凭据…") {
                                    showOAuthSetupSheet = true
                                }
                                .buttonStyle(SettingsSecondaryButtonStyle())
                                .fixedSize()
                            }
                        } else {
                            Button(syncAndAI.hasGoogleOAuthClient ? "登录账号" : "配置凭据…") {
                                triggerGoogleSignIn()
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                            .disabled(syncAndAI.isBusy)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    if let used = activeAccount?.storageUsedBytes,
                       let limit = activeAccount?.storageLimitBytes, limit > 0 {
                        let ratio = min(1.0, max(0.0, Double(used) / Double(limit)))
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("云端空间")
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(ByteCountFormatter.string(fromByteCount: used, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file))")
                                    .font(CharkleTheme.text(.caption, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: ratio)
                                .progressViewStyle(.linear)
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 11)
                    }
                }
            }

            SettingsCardDivider()

            SettingsRow(
                title: "云端目录",
                subtitle: draftConfig.resolvedSharedFolderID != nil ? "已绑定下方共享目录" : nil
            ) {
                TextField("Charkle", text: $draftConfig.rootFolderName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 210)
                    .disabled(draftConfig.resolvedSharedFolderID != nil)
                    .focused($isRootFolderFieldFocused)
                    .onSubmit {
                        persistIfReady()
                    }
                    .onChange(of: isRootFolderFieldFocused) { wasFocused, nowFocused in
                        if wasFocused && !nowFocused {
                            persistIfReady()
                        }
                    }
            }
        }
    }

    // MARK: - Google Drive Shared Collaboration

    private var googleSharedCollaborationSection: some View {
        let isSignedIn = syncAndAI.syncStatus.account != nil
            && syncAndAI.syncStatus.account?.source != "WebDAV"
            && syncAndAI.syncStatus.account?.source != "本地文件夹"
            && syncAndAI.syncStatus.account?.source != "gdirect"
            && syncAndAI.syncStatus.account?.source != "gdirect mount"
        let trimmed = draftConfig.sharedFolderURLOrID.trimmingCharacters(in: .whitespacesAndNewlines)

        return SettingsSection("团队共享") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("共享目录")
                            .font(CharkleTheme.text(.body, weight: .medium))
                        if let sharedID = draftConfig.resolvedSharedFolderID {
                            Text("ID：\(String(sharedID.prefix(12)))…")
                                .font(CharkleTheme.text(.caption))
                                .foregroundStyle(SettingsPalette.positiveInk(for: colorScheme))
                        } else if !trimmed.isEmpty {
                            Text("链接或 ID 格式无效")
                                .font(CharkleTheme.text(.caption))
                                .foregroundStyle(SettingsPalette.warningInk(for: colorScheme))
                        }
                    }
                    Spacer(minLength: 8)
                    if isSignedIn {
                        Menu {
                            if syncAndAI.sharedFolders.isEmpty {
                                Button("加载共享目录…") {
                                    Task { await syncAndAI.loadSharedFolders() }
                                }
                            } else {
                                ForEach(syncAndAI.sharedFolders, id: \.id) { folder in
                                    Button {
                                        draftConfig.sharedFolderURLOrID = folder.webViewLink ?? folder.id
                                        persistIfReady(message: "已绑定「\(folder.name)」")
                                    } label: {
                                        Label(folder.name, systemImage: "folder.badge.person.crop")
                                    }
                                }
                                Divider()
                                Button("刷新列表") {
                                    Task { await syncAndAI.loadSharedFolders() }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if syncAndAI.isLoadingSharedFolders {
                                    ProgressView().controlSize(.mini)
                                }
                                Text("与我共享")
                                    .font(CharkleTheme.text(.body, weight: .medium))
                                CharkleDropdownChevron(size: 8.5)
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(CharkleButtonStyle(.standard, size: .sm))
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .task(id: isSignedIn) {
                            if isSignedIn && syncAndAI.sharedFolders.isEmpty && !syncAndAI.isLoadingSharedFolders {
                                await syncAndAI.loadSharedFolders()
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("文件夹链接或 ID", text: $draftConfig.sharedFolderURLOrID)
                        .textFieldStyle(.roundedBorder)
                        .focused($isSharedFolderFieldFocused)
                        .onSubmit {
                            persistIfReady()
                        }
                        .onChange(of: isSharedFolderFieldFocused) { wasFocused, nowFocused in
                            if wasFocused && !nowFocused {
                                persistIfReady()
                            }
                        }

                    if !trimmed.isEmpty {
                        Button("清除") {
                            draftConfig.sharedFolderURLOrID = ""
                            persistIfReady()
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
    }

    // MARK: - WebDAV Account Section

    private var webDAVAccountSection: some View {
        let isConnected = syncAndAI.syncStatus.account?.source == "WebDAV"
        let host = URL(string: draftConfig.webDAVServerURL)?.host() ?? draftConfig.webDAVServerURL

        return SettingsSection("WebDAV") {
            SettingsRow(
                title: host.isEmpty ? "未配置服务器" : host,
                subtitle: host.isEmpty
                    ? nil
                    : "\(draftConfig.webDAVUsername.isEmpty ? "—" : draftConfig.webDAVUsername)，\(draftConfig.webDAVRemotePath)",
                subtitleColor: isConnected ? SettingsPalette.positiveInk(for: colorScheme) : .secondary
            ) {
                HStack(spacing: 8) {
                    Button("测试连接") {
                        let cfg = draftConfig
                        Task { _ = await syncAndAI.testWebDAVConnection(config: cfg, password: nil) }
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                    .disabled(draftConfig.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || syncAndAI.isBusy)

                    Button("编辑…") {
                        openWebDAVEditor()
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                }
            }
        }
    }

    // MARK: - Sync Preferences

    private var syncPreferencesSection: some View {
        let presetValues = Set(DriveSyncConfig.autoSyncIntervalOptions.map(\.seconds))
        return SettingsSection("同步偏好") {
            SettingsRow(
                title: "自动同步间隔"
            ) {
                Picker("自动同步间隔", selection: $draftConfig.autoSyncIntervalSeconds) {
                    ForEach(DriveSyncConfig.autoSyncIntervalOptions, id: \.seconds) { option in
                        Text(option.label).tag(option.seconds)
                    }
                    if !presetValues.contains(draftConfig.autoSyncIntervalSeconds) {
                        Text("每 \(draftConfig.autoSyncIntervalSeconds) 秒")
                            .tag(draftConfig.autoSyncIntervalSeconds)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 132)
                .onChange(of: draftConfig.autoSyncIntervalSeconds) { _, _ in
                    persistIfReady()
                }
            }

            SettingsCardDivider()

            SettingsRow(
                title: "同步预览图"
            ) {
                Toggle("", isOn: $draftConfig.syncThumbnails)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: draftConfig.syncThumbnails) { _, _ in
                        persistIfReady()
                    }
            }

            SettingsCardDivider()

            SettingsRow(
                title: "同步搜索索引"
            ) {
                Toggle("", isOn: $draftConfig.syncEmbeddings)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: draftConfig.syncEmbeddings) { _, _ in
                        persistIfReady()
                    }
            }
        }
    }

    // MARK: - WebDAV Editor Sheet

    private var webDAVEditorSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.connected.to.line.below.fill")
                    .font(.system(size: 18))
                Text("WebDAV 配置")
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                Spacer()
            }

            SettingsSheetFeedbackBanner(syncAndAI: syncAndAI)

            VStack(alignment: .leading, spacing: 10) {
                fieldRow("服务器地址") {
                    TextField("https://dav.jianguoyun.com/dav/", text: $webDAVDraftURL)
                        .textFieldStyle(.roundedBorder)
                }
                fieldRow("用户名") {
                    TextField("邮箱或用户名", text: $webDAVDraftUsername)
                        .textFieldStyle(.roundedBorder)
                }
                fieldRow("应用密码") {
                    SecureField(syncAndAI.hasWebDAVPassword ? "••••••••（留空不变）" : "密码或应用授权码", text: $webDAVPasswordInput)
                        .textFieldStyle(.roundedBorder)
                }
                fieldRow("远端路径") {
                    TextField("/Charkle", text: $webDAVDraftRemotePath)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                Button("取消") {
                    showWebDAVConfigSheet = false
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("测试连接") {
                    var testCfg = draftConfig
                    testCfg.mode = .webDAV
                    testCfg.webDAVServerURL = webDAVDraftURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    testCfg.webDAVUsername = webDAVDraftUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                    testCfg.webDAVRemotePath = webDAVDraftRemotePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    let pwd = webDAVPasswordInput
                    Task {
                        let ok = await syncAndAI.testWebDAVConnection(config: testCfg, password: pwd.isEmpty ? nil : pwd)
                        if ok {
                            draftConfig = syncAndAI.syncConfig
                            webDAVPasswordInput = ""
                        }
                    }
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .disabled(webDAVDraftURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || syncAndAI.isBusy)

                Button("保存") {
                    var updated = draftConfig
                    updated.mode = .webDAV
                    updated.webDAVServerURL = webDAVDraftURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.webDAVUsername = webDAVDraftUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.webDAVRemotePath = webDAVDraftRemotePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    let pwd = webDAVPasswordInput
                    Task {
                        if !pwd.isEmpty {
                            _ = await syncAndAI.saveWebDAVPassword(pwd)
                            webDAVPasswordInput = ""
                        }
                        await syncAndAI.saveSyncConfig(updated, quiet: false)
                        draftConfig = syncAndAI.syncConfig
                        showWebDAVConfigSheet = false
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(webDAVDraftURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || syncAndAI.isBusy)
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private func fieldRow<F: View>(_ label: String, @ViewBuilder field: () -> F) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(CharkleTheme.text(.caption, weight: .medium))
                .foregroundStyle(.secondary)
            field()
        }
    }

    // MARK: - Helpers

    private func openWebDAVEditor() {
        syncAndAI.errorMessage = nil
        syncAndAI.statusMessage = nil
        webDAVDraftURL = draftConfig.webDAVServerURL
        webDAVDraftUsername = draftConfig.webDAVUsername
        webDAVDraftRemotePath = draftConfig.webDAVRemotePath.isEmpty ? "/Charkle" : draftConfig.webDAVRemotePath
        webDAVPasswordInput = ""
        showWebDAVConfigSheet = true
    }

    private func triggerGoogleSignIn() {
        Task {
            if syncAndAI.hasGoogleOAuthClient {
                _ = await syncAndAI.signInGoogleDrive()
            } else {
                showOAuthSetupSheet = true
            }
        }
    }

    private func persistIfReady(message: String? = nil) {
        guard didLoadDraft else { return }
        let snapshot = draftConfig
        guard snapshot != syncAndAI.syncConfig else { return }
        Task {
            await syncAndAI.saveSyncConfig(
                snapshot,
                quiet: message == nil,
                successMessage: message
            )
        }
    }

    private func googleAccountHint(hasOAuth: Bool, hasGDirect: Bool, isFallback: Bool) -> String? {
        if isFallback {
            return "当前使用本机备用通道"
        }
        if !hasOAuth {
            return hasGDirect ? "已检测到本机凭据" : "需先配置 OAuth 凭据"
        }
        return nil
    }

    private func syncIndicatorColor(_ status: SyncStatus) -> Color {
        switch status.phase {
        case .error: return SettingsPalette.destructiveInk(for: colorScheme)
        case .scanning, .uploading, .downloading, .merging: return SettingsPalette.warningInk(for: colorScheme)
        case .idle:
            if status.pendingOpCount > 0 { return SettingsPalette.warningInk(for: colorScheme) }
            return status.lastSyncedAt != nil ? SettingsPalette.positiveInk(for: colorScheme) : .secondary
        }
    }

    private func syncIdleHeadline(_ status: SyncStatus) -> String {
        if case .error = status.phase { return "同步异常" }
        if status.pendingOpCount > 0 { return "待同步 \(status.pendingOpCount) 项" }
        return status.lastSyncedAt != nil ? "已同步" : "等待同步"
    }

    private func syncSubheadline(status: SyncStatus, isSyncing: Bool) -> String {
        if isSyncing {
            if let detail = status.currentDetail, !detail.isEmpty { return detail }
            return draftConfig.activeStorageLocationSummary
        }
        if let err = status.lastError, !err.isEmpty { return err }
        return draftConfig.activeStorageLocationSummary
    }
}

private struct DesktopBackendEditorSheetView: View {
    let isNew: Bool
    let syncAndAI: SyncAndAIStore
    let onDismiss: () -> Void

    @State private var draft: SyncBackendProfile
    @State private var webDAVPassword: String = ""

    init(initial: SyncBackendProfile, isNew: Bool, syncAndAI: SyncAndAIStore, onDismiss: @escaping () -> Void) {
        self._draft = State(initialValue: initial)
        self.isNew = isNew
        self.syncAndAI = syncAndAI
        self.onDismiss = onDismiss
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: draft.mode == .iCloudDrive ? "icloud" : "externaldrive.connected.to.line.below")
                    .font(.system(size: 18))
                Text(isNew ? "添加同步后端" : "编辑同步后端")
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                Spacer()
            }

            SettingsSheetFeedbackBanner(syncAndAI: syncAndAI)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("名称")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("iCloud Drive / NAS", text: $draft.name)
                        .textFieldStyle(.roundedBorder)
                }

                if isNew {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("类型")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $draft.mode) {
                            Text("iCloud Drive").tag(DriveTransportMode.iCloudDrive)
                            Text("Google Drive").tag(DriveTransportMode.directAPIWithGDirect)
                            Text("WebDAV").tag(DriveTransportMode.webDAV)
                            Text("本地目录").tag(DriveTransportMode.localOnly)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                }

                switch draft.mode {
                case .iCloudDrive:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("目录名称")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("Charkle", text: $draft.iCloudFolderName)
                            .textFieldStyle(.roundedBorder)

                        Text("自定义路径（可选）")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField("默认 iCloud Drive/\(draft.iCloudFolderName.isEmpty ? "Charkle" : draft.iCloudFolderName)", text: $draft.iCloudCustomFolderPath)
                                .textFieldStyle(.roundedBorder)
                            Button("选择…") {
                                let initial = draft.iCloudCustomFolderPath.isEmpty
                                    ? (ICloudDriveTransport.macOSCloudDocsURL()?.path ?? NSHomeDirectory())
                                    : draft.iCloudCustomFolderPath
                                if let picked = SettingsHelpers.pickLocalDirectory(initialPath: initial) {
                                    draft.iCloudCustomFolderPath = picked
                                }
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                        }
                    }

                case .directAPIWithGDirect, .gdirectMount:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("云端路径")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("Charkle", text: $draft.rootFolderName)
                            .textFieldStyle(.roundedBorder)
                        Text("共享目录（可选）")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("文件夹链接或 ID", text: $draft.sharedFolderURLOrID)
                            .textFieldStyle(.roundedBorder)
                    }

                case .webDAV:
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("服务器地址", text: $draft.webDAVServerURL)
                            .textFieldStyle(.roundedBorder)
                        HStack(spacing: 8) {
                            TextField("用户名", text: $draft.webDAVUsername)
                                .textFieldStyle(.roundedBorder)
                            SecureField("密码（留空不变）", text: $webDAVPassword)
                                .textFieldStyle(.roundedBorder)
                        }
                        TextField("远端路径（/Charkle）", text: $draft.webDAVRemotePath)
                            .textFieldStyle(.roundedBorder)
                    }

                case .localOnly:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本地目录")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField("~/Pictures/Charkle", text: $draft.localLibraryPath)
                                .textFieldStyle(.roundedBorder)
                            Button("选择…") {
                                if let picked = SettingsHelpers.pickLocalDirectory(initialPath: draft.localLibraryPath) {
                                    draft.localLibraryPath = picked
                                }
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                        }
                    }
                }
            }

            HStack {
                Button("取消", action: onDismiss)
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button("测试连接") {
                    let candidate = draft
                    let pwd = webDAVPassword
                    Task {
                        _ = await syncAndAI.testBackendConnection(candidate, webDAVPassword: pwd.isEmpty ? nil : pwd)
                    }
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .disabled(syncAndAI.isBusy)

                Button("保存") {
                    var finalProfile = draft
                    if finalProfile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        finalProfile.name = finalProfile.mode.localizedLabel
                    }
                    let pwd = webDAVPassword
                    Task {
                        if await syncAndAI.upsertBackend(finalProfile, webDAVPassword: pwd.isEmpty ? nil : pwd) {
                            onDismiss()
                        }
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(syncAndAI.isBusy)
            }
        }
        .padding(22)
        .frame(width: 500)
    }
}
