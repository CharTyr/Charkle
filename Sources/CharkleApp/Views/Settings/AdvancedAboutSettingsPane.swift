import AppKit
import CharkleCore
import SwiftUI

/// Tab 9: 高级与关于 (Advanced & About) — Houses lower-level `gdirect` routing, mount mode,
/// OAuth credential management, local visual index rebuild, data directory access, and app info.
public struct AdvancedAboutSettingsPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.charkleAppUpdater) private var environmentAppUpdater

    public let library: LibraryStore
    public let syncAndAI: SyncAndAIStore
    public let appUpdater: AppUpdateStore?
    public let coordinator: AppCoordinatorStore?

    @State private var draftSyncConfig: DriveSyncConfig = DriveSyncConfig()
    @State private var didLoadDraft: Bool = false
    @State private var showOAuthSetupSheet: Bool = false
    @State private var showGDirectMountSheet: Bool = false

    public init(
        library: LibraryStore,
        syncAndAI: SyncAndAIStore,
        appUpdater: AppUpdateStore? = nil,
        coordinator: AppCoordinatorStore? = nil
    ) {
        self.library = library
        self.syncAndAI = syncAndAI
        self.appUpdater = appUpdater
        self.coordinator = coordinator
    }

    private var resolvedUpdater: AppUpdateStore {
        appUpdater ?? environmentAppUpdater ?? CharkleRuntime.shared.appUpdater
    }

    public var body: some View {
        let snap = syncAndAI.gdirectSnapshot
        let healthyNodeCount = snap.endpoints.filter(\.healthy).count
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.6.1"
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "15"

        VStack(alignment: .leading, spacing: 18) {
            SettingsSection("Google Drive 高级通道") {
                SettingsRow(
                    title: "OAuth 凭据",
                    subtitle: syncAndAI.hasGoogleOAuthClient ? "已配置" : "未配置",
                    subtitleColor: syncAndAI.hasGoogleOAuthClient
                        ? SettingsPalette.positiveInk(for: colorScheme)
                        : .secondary
                ) {
                    HStack(spacing: 8) {
                        if snap.cliPath != nil && !syncAndAI.hasGoogleOAuthClient {
                            Button("导入 gdirect") {
                                Task { _ = await syncAndAI.importGoogleOAuthFromGDirect() }
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                        }

                        Button(syncAndAI.hasGoogleOAuthClient ? "管理凭据…" : "配置凭据…") {
                            showOAuthSetupSheet = true
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "网络受限时使用 gdirect 兜底",
                    subtitle: snap.cliPath == nil
                        ? "未检测到本机 gdirect"
                        : (healthyNodeCount > 0 ? "\(healthyNodeCount) 个可用节点" : nil)
                ) {
                    Toggle("", isOn: $draftSyncConfig.useGDirectIPAcceleration)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(snap.cliPath == nil)
                        .onChange(of: draftSyncConfig.useGDirectIPAcceleration) { _, _ in
                            persistSyncIfReady()
                        }
                }

                if snap.cliPath != nil {
                    SettingsCardDivider()

                    SettingsRow(
                        title: "gdirect 节点",
                        subtitle: healthyNodeCount > 0 ? "\(healthyNodeCount) 个可用节点" : "未测速"
                    ) {
                        HStack(spacing: 8) {
                            Button("重新测速") {
                                Task { await syncAndAI.runGDirectScan() }
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                            .disabled(syncAndAI.isBusy)

                            Button("刷新") {
                                Task { await syncAndAI.probeGDirect() }
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                            .disabled(syncAndAI.isBusy)
                        }
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "本地挂载模式",
                    subtitle: draftSyncConfig.mode == .gdirectMount
                        ? (snap.isMountActive ? draftSyncConfig.mountPath : "未挂载")
                        : nil,
                    subtitleColor: draftSyncConfig.mode == .gdirectMount && snap.isMountActive
                        ? SettingsPalette.positiveInk(for: colorScheme)
                        : .secondary
                ) {
                    Button("管理挂载…") {
                        showGDirectMountSheet = true
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                }
            }

            SettingsSection("索引与数据") {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsRow(
                        title: "重建视觉与文字索引",
                        subtitle: rebuildSubtitle
                    ) {
                        Button {
                            let ids = Array(library.allAssetsByID.keys)
                            Task {
                                _ = await syncAndAI.rebuildLocalVisualIndex(assetIDs: ids)
                                await library.refreshAll()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if syncAndAI.isRebuildingVisualIndex {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(syncAndAI.isRebuildingVisualIndex ? "索引中…" : "重新索引")
                            }
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                        .disabled(syncAndAI.isRebuildingVisualIndex || library.allAssetsByID.isEmpty)
                    }

                    if let progress = syncAndAI.rebuildVisualIndexProgress, progress.total > 0 {
                        ProgressView(value: Double(progress.completed) / Double(progress.total))
                            .progressViewStyle(.linear)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 11)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "应用数据目录",
                    subtitle: "~/Library/Application Support/Charkle"
                ) {
                    Button("访达打开") {
                        let dir = ExternalAgentConfigStore.defaultDirectory()
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(dir)
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                }
            }

            softwareUpdateSection(appVersion: appVersion, buildNumber: buildNumber)

            SettingsSection("关于") {
                HStack(spacing: 14) {
                    if let icon = CharkleAppIconManager.shared.previewImage(for: CharkleAppIconManager.shared.currentVariant) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous))
                    } else {
                        CharkleBrandMark(size: 34)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Charkle")
                            .font(CharkleTheme.text(.body, weight: .semibold))
                        Text("v\(appVersion) (\(buildNumber))")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .onAppear {
            draftSyncConfig = syncAndAI.syncConfig
            didLoadDraft = true
        }
        .onChange(of: syncAndAI.syncConfig) { _, latest in
            draftSyncConfig = latest
        }
        .sheet(isPresented: $showOAuthSetupSheet) {
            GoogleOAuthSetupSheet(syncAndAI: syncAndAI, autoSignInAfterSave: false)
        }
        .sheet(isPresented: $showGDirectMountSheet) {
            gdirectMountSheet
        }
    }

    private var rebuildSubtitle: String {
        if let progress = syncAndAI.rebuildVisualIndexProgress {
            return "重建中（\(progress.completed) / \(progress.total)）"
        }
        return "共 \(library.allAssetsByID.count) 项素材"
    }

    // MARK: - Software Updates Section

    @ViewBuilder
    private func softwareUpdateSection(appVersion: String, buildNumber: String) -> some View {
        let updater = resolvedUpdater

        SettingsSection("软件更新") {
            SettingsRow(
                title: "版本 v\(appVersion) (\(buildNumber))",
                subtitle: updateStatusSubtitle(for: updater),
                subtitleColor: updateStatusColor(for: updater)
            ) {
                Button {
                    updater.checkForUpdatesManually(presentSheet: false)
                } label: {
                    HStack(spacing: 5) {
                        if updater.isChecking {
                            ProgressView().controlSize(.mini)
                        }
                        Text(updater.isChecking ? "检查中…" : "检查更新")
                    }
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .fixedSize()
                .disabled(updater.isBusy)
            }

            if updater.hasPendingUpdateBanner {
                SettingsCardDivider()
                inlineUpdateBannerRow(for: updater)
            }

            SettingsCardDivider()

            SettingsRow(
                title: "启动时自动检查更新"
            ) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { updater.autoCheckUpdates },
                        set: { newVal in
                            guard updater.autoCheckUpdates != newVal else { return }
                            updater.autoCheckUpdates = newVal
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if let skipped = updater.skippedVersion {
                SettingsCardDivider()
                SettingsRow(
                    title: "已跳过 v\(skipped)"
                ) {
                    Button("恢复提醒") {
                        updater.clearSkippedVersion()
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                }
            }
        }
    }

    private func updateStatusSubtitle(for updater: AppUpdateStore) -> String? {
        switch updater.state {
        case .checking:
            return "正在检查更新…"
        case .upToDate(let checkedAt):
            return "已是最新版本，\(SettingsHelpers.relativeTimeText(checkedAt))"
        case .available(let update):
            return "发现新版本 \(update.tagName)"
        case .downloading(let update, let progress, _, _):
            let pct = Int((min(1.0, max(0.0, progress)) * 100).rounded())
            return "正在下载 \(update.tagName)（\(pct)%）"
        case .verifying:
            return "正在校验安装包…"
        case .readyToInstall(let update, _, _):
            return "\(update.tagName) 已就绪"
        case .installing(let update):
            return "正在安装 \(update.tagName)…"
        case .manualInstallRequired(let update, _):
            return "\(update.tagName) 需手动安装"
        case .failed(let message):
            return message
        case .idle:
            return updater.lastUpdateCheckAt.map { "上次检查：\(SettingsHelpers.relativeTimeText($0))" }
        }
    }

    private func updateStatusColor(for updater: AppUpdateStore) -> Color? {
        switch updater.state {
        case .available:
            return CharkleTheme.accent(for: colorScheme, source: accentSource)
        case .readyToInstall, .upToDate:
            return SettingsPalette.positiveInk(for: colorScheme)
        case .manualInstallRequired:
            return SettingsPalette.warningInk(for: colorScheme)
        case .failed:
            return SettingsPalette.destructiveInk(for: colorScheme)
        default:
            return nil
        }
    }

    @ViewBuilder
    private func inlineUpdateBannerRow(for updater: AppUpdateStore) -> some View {
        let activeAccent = CharkleTheme.accent(for: colorScheme, source: accentSource)

        switch updater.state {
        case .available(let update):
            SettingsRow(
                title: "新版本 \(update.tagName)",
                subtitle: update.assetName
            ) {
                HStack(spacing: 8) {
                    Button("更新说明") {
                        updater.isUpdateSheetPresented = true
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()

                    Button("下载更新") {
                        updater.downloadAndPrepareUpdate()
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .fixedSize()
                }
            }

        case .downloading(let update, let progress, let downloadedBytes, let totalBytes):
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("下载 \(update.tagName)")
                            .font(CharkleTheme.text(.body, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(inlineDownloadBytesText(downloaded: downloadedBytes, total: totalBytes, progress: progress))
                            .font(CharkleTheme.text(.caption))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    Button("详情") {
                        updater.isUpdateSheetPresented = true
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()

                    Button("取消") {
                        updater.cancelDownload()
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                }

                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(activeAccent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

        case .verifying:
            SettingsRow(
                title: "正在校验安装包…"
            ) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Button("详情") {
                        updater.isUpdateSheetPresented = true
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                }
            }

        case .readyToInstall(let update, _, _):
            SettingsRow(
                title: "\(update.tagName) 已就绪",
                subtitle: "重启后生效",
                subtitleColor: SettingsPalette.positiveInk(for: colorScheme)
            ) {
                HStack(spacing: 8) {
                    Button("详情") {
                        updater.isUpdateSheetPresented = true
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()

                    Button("安装并重启") {
                        CharkleRuntime.shared.guardLeavingActiveMoodboardIfNeeded {
                            updater.installAndRelaunch {
                                CharkleRuntime.shared.markTerminating()
                            }
                        }
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .fixedSize()
                }
            }

        case .installing(let update):
            SettingsRow(
                title: "正在安装 \(update.tagName)…"
            ) {
                ProgressView().controlSize(.small)
            }

        case .manualInstallRequired(let update, let dmgURL):
            SettingsRow(
                title: "\(update.tagName) 需手动安装",
                subtitle: updater.manualInstallReason ?? dmgURL.lastPathComponent,
                subtitleColor: SettingsPalette.warningInk(for: colorScheme)
            ) {
                HStack(spacing: 8) {
                    Button("访达显示") {
                        updater.revealDownloadedDMG()
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()

                    Button("打开安装包") {
                        updater.openDownloadedDMG()
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .fixedSize()
                }
            }

        default:
            EmptyView()
        }
    }

    private static let downloadByteFormatter: ByteCountFormatter = {
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = [.useMB, .useKB]
        fmt.countStyle = .file
        fmt.includesUnit = true
        return fmt
    }()

    private func inlineDownloadBytesText(downloaded: Int64, total: Int64, progress: Double) -> String {
        let fmt = Self.downloadByteFormatter
        let pct = Int((min(1.0, max(0.0, progress)) * 100).rounded())
        let down = fmt.string(fromByteCount: max(0, downloaded))
        if total > 0 {
            return "\(down) / \(fmt.string(fromByteCount: total))（\(pct)%）"
        }
        return "\(down)（\(pct)%）"
    }

    // MARK: - gdirect Mount Management Sheet

    private var gdirectMountSheet: some View {
        let snap = syncAndAI.gdirectSnapshot
        let gdirectEmail = draftSyncConfig.selectedGDirectAccount ?? snap.defaultAccount ?? snap.accounts.first
        let isMountMode = draftSyncConfig.mode == .gdirectMount

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.checkmark")
                    .font(.system(size: 18))
                Text("本地挂载管理")
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                Spacer()
            }

            HStack {
                Text("接入模式")
                    .font(CharkleTheme.text(.body, weight: .medium))
                Spacer()
                Picker("", selection: Binding<DriveTransportMode>(
                    get: { draftSyncConfig.mode == .gdirectMount ? .gdirectMount : .directAPIWithGDirect },
                    set: { newMode in
                        draftSyncConfig.mode = newMode
                        persistSyncIfReady()
                    }
                )) {
                    Text("直连 API").tag(DriveTransportMode.directAPIWithGDirect)
                    Text("本地挂载").tag(DriveTransportMode.gdirectMount)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            .padding(12)
            .background(
                SettingsPalette.subtleFill(for: colorScheme),
                in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                    .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
            )

            if snap.accounts.count > 1 {
                HStack {
                    Text("gdirect 账号")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { gdirectEmail ?? snap.accounts.first ?? "" },
                        set: { newEmail in
                            draftSyncConfig.selectedGDirectAccount = newEmail
                            persistSyncIfReady()
                        }
                    )) {
                        ForEach(snap.accounts, id: \.self) { email in
                            Text(email).tag(email)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 230)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("挂载目录")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(NSHomeDirectory() + "/GoogleDrive", text: $draftSyncConfig.mountPath)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { persistSyncIfReady() }
            }

            HStack(spacing: 8) {
                if snap.isMountActive {
                    Button("卸载") {
                        Task { await syncAndAI.runGDirectUnmount() }
                    }
                    .buttonStyle(SettingsDestructiveButtonStyle())
                    .disabled(syncAndAI.isBusy)
                } else if snap.cliPath != nil, gdirectEmail != nil {
                    Button("立即挂载") {
                        persistSyncIfReady()
                        Task { await syncAndAI.runGDirectMount(path: draftSyncConfig.mountPath) }
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .disabled(syncAndAI.isBusy)
                } else {
                    Text(snap.cliPath == nil ? "未检测到 gdirect" : "未登录 gdirect 账号")
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isMountMode && snap.isMountActive {
                    Button("立即同步") {
                        Task { _ = await syncAndAI.syncNow() }
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .disabled(syncAndAI.isBusy)
                }

                Button("完成") {
                    persistSyncIfReady()
                    showGDirectMountSheet = false
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    private func persistSyncIfReady(message: String? = nil) {
        guard didLoadDraft else { return }
        let snapshot = draftSyncConfig
        guard snapshot != syncAndAI.syncConfig else { return }
        Task {
            await syncAndAI.saveSyncConfig(
                snapshot,
                quiet: message == nil,
                successMessage: message
            )
        }
    }
}
