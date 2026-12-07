import AppKit
import CharkleCore
import SwiftUI

/// Tab 2: 素材库 (Library) — Current storage location, guided lossless migration/switch wizard,
/// and two-tier local disk cache management.
public struct LibrarySettingsPane: View {
    @Environment(\.colorScheme) private var colorScheme

    public let coordinator: AppCoordinatorStore
    public let syncAndAI: SyncAndAIStore
    public let onImportMaterialPackage: (() -> Void)?
    public let onOpenSmartDeduplication: (() -> Void)?

    @State private var cacheBudgetGB: Double = 10.0
    @State private var didSyncInitialBudget: Bool = false

    @State private var showLocationWizard: Bool = false
    @State private var wizardAction: LocationWizardAction = .migrate
    @State private var draftTargetConfig: DriveSyncConfig = DriveSyncConfig()
    @State private var migrationWebDAVPassword: String = ""
    @State private var showDownloadedVideosList: Bool = false
    @State private var activeVideoLoginPlatform: VideoAuthPlatform? = nil

    private enum LocationWizardAction: String, CaseIterable {
        case migrate
        case switchOnly

        var label: String {
            switch self {
            case .migrate: "迁移数据"
            case .switchOnly: "仅切换位置"
            }
        }
    }

    public init(
        coordinator: AppCoordinatorStore,
        syncAndAI: SyncAndAIStore,
        onImportMaterialPackage: (() -> Void)? = nil,
        onOpenSmartDeduplication: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.syncAndAI = syncAndAI
        self.onImportMaterialPackage = onImportMaterialPackage
        self.onOpenSmartDeduplication = onOpenSmartDeduplication
    }

    public var body: some View {
        let cfg = syncAndAI.syncConfig
        let stats = syncAndAI.cacheStats
        let totalUsed = stats.thumbnailBytes + stats.originalCacheBytes + stats.pinnedOfflineBytes
        let barScale = max(Int64(1), max(totalUsed, stats.budgetBytes))

        VStack(alignment: .leading, spacing: 18) {
            SettingsSection("存储位置") {
                SettingsRow(
                    title: storageHeadline(for: cfg),
                    subtitle: cfg.activeStorageLocationSummary,
                    subtitleColor: cfg.mode == .localOnly ? .secondary : SettingsPalette.positiveInk(for: colorScheme)
                ) {
                    HStack(spacing: 8) {
                        if cfg.mode == .localOnly {
                            Button("访达打开") {
                                let url = URL(
                                    fileURLWithPath: (cfg.localLibraryPath as NSString).expandingTildeInPath,
                                    isDirectory: true
                                )
                                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(url)
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                        } else {
                            Button("同步设置") {
                                coordinator.selectedSettingsTab = .sync
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                        }

                        Button("迁移存储…") {
                            syncAndAI.errorMessage = nil
                            syncAndAI.statusMessage = nil
                            draftTargetConfig = syncAndAI.syncConfig
                            if draftTargetConfig.mode == .gdirectMount {
                                draftTargetConfig.mode = .directAPIWithGDirect
                            }
                            wizardAction = .migrate
                            migrationWebDAVPassword = ""
                            showLocationWizard = true
                        }
                        .buttonStyle(SettingsPrimaryButtonStyle())
                        .fixedSize()
                        .disabled(syncAndAI.isBusy)
                    }
                }

                if cfg.mode == .localOnly {
                    SettingsCardDivider()

                    SettingsRow(
                        title: "扫描本机目录"
                    ) {
                        Button {
                            Task { _ = await syncAndAI.syncNow() }
                        } label: {
                            HStack(spacing: 5) {
                                if syncAndAI.isBusy { ProgressView().controlSize(.mini) }
                                Text("立即扫描")
                            }
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                        .disabled(syncAndAI.isBusy)
                    }
                }
            }

            SettingsSection("导入与整理") {
                SettingsRow(
                    title: "本地文件导入方式",
                    subtitle: "移动：核对一致后把原文件移至系统废纸篓；连接：原文件保留在原处，仅云同步时上传"
                ) {
                    LocalImportModePicker(coordinator: coordinator)
                        .accessibilityLabel("本地文件导入方式")
                }

                SettingsCardDivider()

                SettingsRow(title: "改标题时同时重命名文件") {
                    Picker("改标题时同时重命名文件", selection: Binding(
                        get: { coordinator.renameFileWithTitle },
                        set: { coordinator.renameFileWithTitle = $0 }
                    )) {
                        Text("每次询问").tag(AppCoordinatorStore.RenameFileWithTitle.ask)
                        Text("总是").tag(AppCoordinatorStore.RenameFileWithTitle.always)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }

                if onImportMaterialPackage != nil || onOpenSmartDeduplication != nil {
                    SettingsCardDivider()
                }
                if let onImportMaterialPackage {
                    SettingsRow(
                        title: "导入素材包",
                        subtitle: ".eaglepack / .library / .pur"
                    ) {
                        Button("选择文件…") {
                            onImportMaterialPackage()
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                    }
                }

                if onImportMaterialPackage != nil && onOpenSmartDeduplication != nil {
                    SettingsCardDivider()
                }

                if let onOpenSmartDeduplication {
                    SettingsRow(
                        title: "智能去重"
                    ) {
                        Button("扫描重复…") {
                            onOpenSmartDeduplication()
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                    }
                }
            }

            SettingsSection("本机缓存") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("已使用")
                            .font(CharkleTheme.text(.body, weight: .medium))
                        Spacer()
                        Text("\(ByteCountFormatter.string(fromByteCount: totalUsed, countStyle: .file)) / \(Int(cacheBudgetGB.rounded())) GB")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { geo in
                        let innerW = max(10, geo.size.width - 6)
                        let activeSegments = (stats.thumbnailBytes > 0 ? 1 : 0)
                            + (stats.originalCacheBytes > 0 ? 1 : 0)
                            + (stats.pinnedOfflineBytes > 0 ? 1 : 0)
                        let availableW = max(8, innerW - CGFloat(max(0, activeSegments - 1)) * 2)
                        let rawThumb = stats.thumbnailBytes > 0 ? max(8, availableW * CGFloat(Double(stats.thumbnailBytes) / Double(barScale))) : 0
                        let rawOrig = stats.originalCacheBytes > 0 ? max(8, availableW * CGFloat(Double(stats.originalCacheBytes) / Double(barScale))) : 0
                        let rawPin = stats.pinnedOfflineBytes > 0 ? max(8, availableW * CGFloat(Double(stats.pinnedOfflineBytes) / Double(barScale))) : 0
                        let rawSum = rawThumb + rawOrig + rawPin
                        let fitScale = rawSum > availableW ? (availableW / rawSum) : 1.0
                        let thumbW = rawThumb * fitScale
                        let origW = rawOrig * fitScale
                        let pinW = rawPin * fitScale
                        HStack(spacing: 2) {
                            if thumbW > 0 {
                                RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                                    .fill(Color(charkleHex: "#4E7D96"))
                                    .frame(width: thumbW)
                            }
                            if origW > 0 {
                                RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                                    .fill(Color(charkleHex: "#D4A373"))
                                    .frame(width: origW)
                            }
                            if pinW > 0 {
                                RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                                    .fill(Color(charkleHex: "#6B8E76"))
                                    .frame(width: pinW)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(3)
                        .background(
                            SettingsPalette.subtleFill(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                        )
                    }
                    .frame(height: 18)

                    HStack(spacing: 20) {
                        legendItem(color: Color(charkleHex: "#4E7D96"), title: "预览图", bytes: stats.thumbnailBytes)
                        legendItem(color: Color(charkleHex: "#D4A373"), title: "临时原件（\(stats.cachedOriginalCount)）", bytes: stats.originalCacheBytes)
                        legendItem(color: Color(charkleHex: "#6B8E76"), title: "保留本地（\(stats.pinnedAssetCount)）", bytes: stats.pinnedOfflineBytes)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                SettingsCardDivider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("缓存上限")
                            .font(CharkleTheme.text(.body, weight: .medium))
                        Spacer()
                        Text("\(Int(cacheBudgetGB.rounded())) GB")
                            .font(CharkleTheme.text(.body, weight: .semibold))
                            .monospacedDigit()
                    }
                    Slider(value: $cacheBudgetGB, in: 2...100, step: 1) { editing in
                        if !editing {
                            Task { await syncAndAI.setCacheBudgetGB(cacheBudgetGB) }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                SettingsCardDivider()

                SettingsRow(
                    title: "临时原件缓存"
                ) {
                    Button("清理缓存") {
                        Task { await syncAndAI.evictCacheNow() }
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                    .disabled(syncAndAI.isBusy)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "已下载视频缓存",
                    subtitle: downloadedVideoCacheSubtitle(stats)
                ) {
                    Button("释放可回收视频") {
                        Task { _ = await syncAndAI.releaseAllDownloadedVideoCache(includePinned: false) }
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                    .disabled(syncAndAI.isBusy || stats.reclaimableVideoCount == 0)
                }

                if !syncAndAI.downloadedVideoCacheItems.isEmpty {
                    SettingsCardDivider()

                    CharkleDisclosureGroup(isExpanded: $showDownloadedVideosList) {
                        VStack(spacing: 6) {
                            ForEach(syncAndAI.downloadedVideoCacheItems) { item in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(CharkleTheme.text(.caption, weight: .medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        HStack(spacing: 6) {
                                            Text(ByteCountFormatter.string(fromByteCount: item.fileSizeBytes, countStyle: .file))
                                                .font(CharkleTheme.text(.caption))
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                            Text(item.pinnedOffline ? "离线保留" : "临时缓存")
                                                .font(CharkleTheme.text(.caption, weight: .medium))
                                                .foregroundStyle(
                                                    item.pinnedOffline
                                                        ? SettingsPalette.positiveInk(for: colorScheme)
                                                        : .secondary
                                                )
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Button("释放") {
                                        Task {
                                            _ = await syncAndAI.releaseBookmarkLocalVideos(
                                                assetIDs: [item.assetID],
                                                forcePinned: true
                                            )
                                        }
                                    }
                                    .buttonStyle(SettingsSecondaryButtonStyle())
                                    .fixedSize()
                                    .disabled(syncAndAI.isBusy)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    SettingsPalette.subtleFill(for: colorScheme),
                                    in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                                )
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        HStack(spacing: 8) {
                            Text("查看已下载视频列表")
                                .font(CharkleTheme.text(.body, weight: .medium))
                            Spacer()
                            Text("\(syncAndAI.downloadedVideoCacheItems.count) 项")
                                .font(CharkleTheme.text(.caption))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            SettingsSection("视频平台账号与工具链") {
                ForEach(Array(VideoAuthPlatform.allCases.enumerated()), id: \.element.id) { idx, platform in
                    if idx > 0 {
                        SettingsCardDivider()
                    }
                    let status = syncAndAI.videoAuthStatuses.first(where: { $0.platform == platform })
                        ?? VideoPlatformAccountStatus(platform: platform)
                    SettingsRow(
                        title: platform.displayName,
                        subtitle: videoAccountSubtitle(status),
                        subtitleColor: status.signedIn ? SettingsPalette.positiveInk(for: colorScheme) : .secondary
                    ) {
                        HStack(spacing: 8) {
                            if status.signedIn {
                                Button("退出") {
                                    Task { _ = await syncAndAI.signOutVideoPlatform(platform) }
                                }
                                .buttonStyle(SettingsSecondaryButtonStyle())
                                .fixedSize()
                                .disabled(syncAndAI.isBusy)
                            }
                            Button(status.signedIn ? "重新登录…" : "登录…") {
                                activeVideoLoginPlatform = platform
                            }
                            .buttonStyle(SettingsPrimaryButtonStyle())
                            .fixedSize()
                            .disabled(syncAndAI.isBusy)
                        }
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "高清下载工具链",
                    subtitle: videoToolchainSubtitle(syncAndAI.videoToolchainStatus),
                    subtitleColor: syncAndAI.videoToolchainStatus.readyForHighRes
                        ? SettingsPalette.positiveInk(for: colorScheme)
                        : .secondary
                ) {
                    HStack(spacing: 8) {
                        Button("检测") {
                            Task { await syncAndAI.probeVideoToolchain() }
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                        .disabled(syncAndAI.isBusy)

                        Button {
                            let needYt = !syncAndAI.videoToolchainStatus.ytDlpInstalled
                            let needFF = !syncAndAI.videoToolchainStatus.ffmpegInstalled
                            Task {
                                _ = await syncAndAI.installVideoToolchain(
                                    installYtDlp: needYt || !needFF,
                                    installFFmpeg: needFF || !needYt
                                )
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if syncAndAI.isInstallingVideoToolchain {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(syncAndAI.videoToolchainStatus.readyForHighRes ? "更新校验" : "安装工具链")
                            }
                        }
                        .buttonStyle(SettingsPrimaryButtonStyle())
                        .fixedSize()
                        .disabled(syncAndAI.isBusy || syncAndAI.isInstallingVideoToolchain)
                    }
                }
            }
        }
        .onAppear {
            syncBudgetFromStoreIfNeeded()
            Task { await syncAndAI.refreshVideoManagementState() }
        }
        .onChange(of: syncAndAI.cacheStats.budgetBytes) { _, _ in
            syncBudgetFromStoreIfNeeded(force: true)
        }
        .sheet(isPresented: $showLocationWizard) {
            storageLocationWizardSheet
        }
        .sheet(item: $activeVideoLoginPlatform) { platform in
            VideoPlatformLoginSheet(platform: platform, syncAndAI: syncAndAI) { _ in
                Task { await syncAndAI.refreshVideoManagementState() }
            }
        }
    }

    private func syncBudgetFromStoreIfNeeded(force: Bool = false) {
        guard force || !didSyncInitialBudget else { return }
        let gb = Double(syncAndAI.cacheStats.budgetBytes) / (1024 * 1024 * 1024)
        if gb > 0 {
            cacheBudgetGB = max(2, min(100, gb))
            didSyncInitialBudget = true
        }
    }

    private func downloadedVideoCacheSubtitle(_ stats: CacheStats) -> String {
        guard stats.downloadedVideoCount > 0 else {
            return "暂无已下载的视频书签原件"
        }
        let totalStr = ByteCountFormatter.string(fromByteCount: stats.downloadedVideoBytes, countStyle: .file)
        let reclaimStr = ByteCountFormatter.string(fromByteCount: stats.reclaimableVideoBytes, countStyle: .file)
        return "共 \(stats.downloadedVideoCount) 项（\(totalStr)），其中可自动回收 \(stats.reclaimableVideoCount) 项（\(reclaimStr)）"
    }

    private func videoAccountSubtitle(_ status: VideoPlatformAccountStatus) -> String {
        guard status.signedIn else {
            return "未登录（登录可解锁更高清晰度与受限视频）"
        }
        var parts: [String] = []
        if let label = status.displayName, !label.isEmpty {
            parts.append(label)
        } else {
            parts.append("已登录")
        }
        if status.isVIP {
            parts.append(status.vipLabel ?? "大会员")
        }
        parts.append("钥匙串加密保存")
        return parts.joined(separator: " / ")
    }

    private func videoToolchainSubtitle(_ status: VideoDownloadToolchainStatus) -> String {
        let yt = status.ytDlpInstalled ? "yt-dlp 已就绪" : "缺少 yt-dlp"
        let ff = status.ffmpegInstalled ? "FFmpeg 已就绪" : "缺少 FFmpeg"
        let js = status.jsRuntime.map { "JS 运行时：\($0)" } ?? "未检测到 deno/node"
        return "\(yt) / \(ff) / \(js)"
    }

    private func storageHeadline(for config: DriveSyncConfig) -> String {
        if config.enabledBackends.count > 1 {
            return "多后端同步（\(config.enabledBackends.count)）"
        }
        switch config.mode {
        case .localOnly: return "本地文件夹"
        case .iCloudDrive: return "iCloud Drive"
        case .directAPIWithGDirect: return "Google Drive"
        case .gdirectMount: return "Google Drive（本地挂载）"
        case .webDAV: return "WebDAV"
        }
    }

    private func legendItem(color: Color, title: String, bytes: Int64) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .monospacedDigit()
            }
        }
    }

    // MARK: - Unified Location Migration / Switch Wizard Sheet

    private var storageLocationWizardSheet: some View {
        let targetModeBinding = Binding<DriveTransportMode>(
            get: { draftTargetConfig.mode == .gdirectMount ? .directAPIWithGDirect : draftTargetConfig.mode },
            set: { draftTargetConfig.mode = $0 }
        )

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("迁移或切换存储")
                        .font(CharkleTheme.text(.headline, weight: .semibold))
                    Text(syncAndAI.syncConfig.activeStorageLocationSummary)
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }

            SettingsSheetFeedbackBanner(syncAndAI: syncAndAI)

            VStack(alignment: .leading, spacing: 6) {
                Text("方式")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("", selection: $wizardAction) {
                    ForEach(LocationWizardAction.allCases, id: \.self) { action in
                        Text(action.label).tag(action)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("目标存储")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("", selection: targetModeBinding) {
                    Text("Google Drive").tag(DriveTransportMode.directAPIWithGDirect)
                    Text("iCloud Drive").tag(DriveTransportMode.iCloudDrive)
                    Text("WebDAV").tag(DriveTransportMode.webDAV)
                    Text("本地").tag(DriveTransportMode.localOnly)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 10) {
                switch draftTargetConfig.mode {
                case .iCloudDrive:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("目录名称")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("Charkle", text: $draftTargetConfig.iCloudFolderName)
                            .textFieldStyle(.roundedBorder)
                    }

                case .directAPIWithGDirect, .gdirectMount:
                    VStack(alignment: .leading, spacing: 4) {
                        Text("云端路径")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("Charkle", text: $draftTargetConfig.rootFolderName)
                            .textFieldStyle(.roundedBorder)
                    }
                    let hasReadyGoogleAccount = (syncAndAI.syncStatus.account != nil
                        && syncAndAI.syncStatus.account?.source != "WebDAV"
                        && syncAndAI.syncStatus.account?.source != "本地文件夹")
                        || syncAndAI.gdirectSnapshot.defaultAccount != nil
                        || !syncAndAI.gdirectSnapshot.accounts.isEmpty
                    if !hasReadyGoogleAccount {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.orange)
                            Text("请先登录 Google 账号")
                                .font(CharkleTheme.text(.caption))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("前往登录") {
                                showLocationWizard = false
                                coordinator.selectedSettingsTab = .sync
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                        }
                    }

                case .webDAV:
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("服务器地址", text: $draftTargetConfig.webDAVServerURL)
                            .textFieldStyle(.roundedBorder)
                        HStack(spacing: 8) {
                            TextField("用户名", text: $draftTargetConfig.webDAVUsername)
                                .textFieldStyle(.roundedBorder)
                            SecureField(syncAndAI.hasWebDAVPassword ? "留空沿用已存密码" : "应用密码", text: $migrationWebDAVPassword)
                                .textFieldStyle(.roundedBorder)
                        }
                        TextField("远端路径（如 /Charkle）", text: $draftTargetConfig.webDAVRemotePath)
                            .textFieldStyle(.roundedBorder)
                    }

                case .localOnly:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本地目录")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField("~/Pictures/Charkle", text: $draftTargetConfig.localLibraryPath)
                                .textFieldStyle(.roundedBorder)
                            Button("选择目录…") {
                                if let picked = SettingsHelpers.pickLocalDirectory(initialPath: draftTargetConfig.localLibraryPath) {
                                    draftTargetConfig.localLibraryPath = picked
                                }
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                        }
                    }
                }
            }

            Text(wizardAction == .migrate ? "无损复制现有文件至新位置" : "仅切换指向，不搬运现有文件")
                .font(CharkleTheme.text(.caption))
                .foregroundStyle(.secondary)

            HStack {
                Button("取消") {
                    showLocationWizard = false
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(syncAndAI.isMigrating)

                Spacer()

                Button {
                    let target = draftTargetConfig
                    let pwd = migrationWebDAVPassword
                    Task {
                        if wizardAction == .migrate {
                            if await syncAndAI.migrateLibraryStorage(
                                to: target,
                                webDAVPassword: pwd.isEmpty ? nil : pwd
                            ) != nil {
                                showLocationWizard = false
                            }
                        } else {
                            if target.mode == .webDAV, !pwd.isEmpty {
                                _ = await syncAndAI.saveWebDAVPassword(pwd)
                            }
                            await syncAndAI.saveSyncConfig(target, quiet: false)
                            showLocationWizard = false
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if syncAndAI.isMigrating {
                            ProgressView().controlSize(.mini)
                        }
                        Text(
                            wizardAction == .migrate
                                ? (syncAndAI.isMigrating ? "迁移中…" : "开始迁移")
                                : "切换位置"
                        )
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .disabled(syncAndAI.isBusy || !canConfirmTarget)
            }
        }
        .padding(22)
        .frame(width: 530)
    }

    private var canConfirmTarget: Bool {
        switch draftTargetConfig.mode {
        case .localOnly:
            return !draftTargetConfig.localLibraryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .iCloudDrive:
            return !draftTargetConfig.iCloudFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !draftTargetConfig.iCloudCustomFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .webDAV:
            return !draftTargetConfig.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .directAPIWithGDirect, .gdirectMount:
            return !draftTargetConfig.rootFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

struct LocalImportModePicker: View {
    @Bindable var coordinator: AppCoordinatorStore

    var body: some View {
        CharkleSegmentedControl(
            selection: $coordinator.localImportMode,
            items: LocalImportMode.allCases.map { .init($0, title: $0.localizedTitle) },
            fullWidth: false
        )
    }
}
