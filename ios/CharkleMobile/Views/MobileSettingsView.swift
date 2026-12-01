import CharkleCore
import SwiftUI

enum MobileSettingsRoute: Hashable, Sendable {
    case sync
    case quickLookFormatRules
    case downloadedVideos
    case aiTagging
}

extension QuickLookPreviewMode {
    /// Touch wording: iPad standard keeps the inspector, iPhone standard keeps the bars.
    var mobileTitle: String {
        switch self {
        case .fillLeft: "标准预览"
        case .cinema: "影院模式"
        }
    }
}

extension QuickLookFormatRule {
    var mobileTitle: String {
        switch self {
        case .global: "跟随默认"
        case .fillLeft: "标准预览"
        case .cinema: "影院模式"
        }
    }
}

/// Unified iOS / iPadOS Settings hub:
/// - Cloud Sync (`同步设置`) lives cleanly as a first-class sub-page (`GoogleDriveSyncSettingsView`)
/// - Local cache budget & eviction live under Storage (`存储与离线缓存`)
/// - Quick capture tips & About info stay clean and focused (no desktop-only clutter)
struct MobileSettingsView: View {
    @Bindable var store: MobileAppStore
    let showDoneButton: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource
    @State private var cacheBudgetGB: Double = 4.0
    @State private var activeVideoLoginPlatform: VideoAuthPlatform?
    @State private var pendingSignOutPlatform: VideoAuthPlatform?

    private var activeAccent: Color {
        MobileTheme.accent(for: colorScheme, source: accentSource)
    }

    private var appVersionSummary: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.6.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "14"
        return "v\(short) (\(build))"
    }

    private var syncStatusColor: Color {
        if case .error = store.syncStatus.phase {
            return MobileTheme.destructive(for: colorScheme)
        }
        if store.isSyncing || store.syncStatus.isSyncing {
            return activeAccent
        }
        return store.hasConnectedCloudBackend
            ? MobileTheme.positive(for: colorScheme)
            : MobileTheme.warning(for: colorScheme)
    }

    private var syncSummarySubtitle: String {
        if store.isSyncing || store.syncStatus.isSyncing {
            return store.syncStatus.currentDetail ?? store.syncStatus.localizedPhaseTitle
        }
        if let err = store.syncStatus.lastError, !err.isEmpty {
            return "同步异常：\(err)"
        }
        let enabledCount = store.syncConfig.enabledBackends.count
        if let syncedAt = store.syncStatus.lastSyncedAt {
            let pending = store.syncStatus.pendingOpCount
            if pending > 0 {
                return "\(store.syncConfig.activeStorageLocationSummary)，\(pending) 条待上传"
            }
            if enabledCount > 1 {
                return "已启用 \(enabledCount) 个后端，\(MobileFormatters.relativeDate(syncedAt))"
            }
            return "\(store.syncConfig.activeStorageLocationSummary)，\(MobileFormatters.relativeDate(syncedAt))"
        }
        if store.hasConnectedCloudBackend {
            return enabledCount > 1
                ? "已启用 \(enabledCount) 个并行同步后端"
                : store.syncConfig.activeStorageLocationSummary
        }
        return "未连接云盘，点击配置同步后端"
    }

    var body: some View {
        Form {
            // 1. Cloud Sync Sub-Item + Quick Action
            Section {
                NavigationLink(value: MobileSettingsRoute.sync) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(syncStatusColor.opacity(colorScheme == .dark ? 0.22 : 0.14))
                                .frame(width: 32, height: 32)
                            Image(systemName: store.hasConnectedCloudBackend ? "icloud.fill" : "icloud")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(syncStatusColor)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("同步设置")
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(syncSummarySubtitle)
                                .font(.system(size: 12.5))
                                .foregroundStyle(
                                    store.syncStatus.lastError != nil
                                        ? MobileTheme.destructive(for: colorScheme)
                                        : MobileTheme.secondaryInk(for: colorScheme)
                                )
                                .lineLimit(2)
                        }

                        Spacer(minLength: 4)

                        if store.isSyncing || store.syncStatus.isSyncing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Circle()
                                .fill(syncStatusColor)
                                .frame(width: 8, height: 8)
                        }
                    }
                    .padding(.vertical, 3)
                }

                if store.syncConfig.enabledBackends.count > 0 {
                    if store.syncStatus.isSyncing, let fraction = store.syncStatus.progressFraction {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: max(0, min(1, fraction)))
                                .tint(MobileTheme.accent(for: colorScheme))
                            Text(store.syncStatus.currentDetail ?? store.syncStatus.localizedPhaseTitle)
                                .font(.system(size: 12))
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                                .lineLimit(1)
                        }
                        .padding(.vertical, 2)
                    } else {
                        Button {
                            MobileHaptics.light()
                            Task { await store.syncNow(quiet: false) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 14, weight: .semibold))
                                Text(
                                    (store.isSyncing || store.syncStatus.isSyncing)
                                        ? "正在双向同步…"
                                        : "立即双向同步"
                                )
                                .font(.system(size: 14.5, weight: .medium))
                            }
                            .foregroundStyle(MobileTheme.accent(for: colorScheme))
                        }
                        .disabled(store.isSyncing || store.syncStatus.isSyncing)
                    }
                }
            } header: {
                Text("云端同步")
            } footer: {
                Text("管理 iCloud Drive、Google Drive、WebDAV 与本地目录的多后端并行同步与授权凭据。")
            }

            // 2. AI Tagging (TypeSafe closed-set)
            Section {
                NavigationLink(value: MobileSettingsRoute.aiTagging) {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(activeAccent)
                            .frame(width: 32, height: 32)
                            .background(activeAccent.opacity(colorScheme == .dark ? 0.22 : 0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("AI 与自动打标")
                                .font(.system(size: 15.5, weight: .semibold))
                            Text(store.aiTaggingSettingsSummary)
                                .font(.system(size: 12.5))
                                .foregroundStyle(
                                    store.typeSafeConfig.enabled && !store.hasStoredTypeSafeKey
                                        ? MobileTheme.warning(for: colorScheme)
                                        : MobileTheme.secondaryInk(for: colorScheme)
                                )
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }

            // 3. Appearance, Accent Source & Gallery Layout Preferences
            Section {
                Picker(
                    "强调色",
                    selection: Binding(
                        get: { store.accentSource },
                        set: { store.setAccentSource($0) }
                    )
                ) {
                    ForEach(MobileAccentSource.allCases) { source in
                        Text(source.shortTitle).tag(source)
                    }
                }

                Picker(
                    "默认画廊视图",
                    selection: Binding(
                        get: { store.defaultGalleryLayoutMode },
                        set: { store.setDefaultGalleryLayoutMode($0) }
                    )
                ) {
                    Label("纵向瀑布流", systemImage: "square.grid.2x2")
                        .tag(GalleryLayoutMode.verticalMasonry)
                    Label("紧凑视图", systemImage: "list.bullet")
                        .tag(GalleryLayoutMode.compactList)
                }

                if !store.scopeLayoutOverrides.isEmpty {
                    HStack {
                        Text("独立视图目录")
                        Spacer()
                        Text("\(store.scopeLayoutOverrides.count) 个")
                            .font(MobileTheme.text(.body).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Button("重置目录视图记忆") {
                        store.resetPerFolderLayoutMemory()
                    }
                    .foregroundStyle(activeAccent)
                }
            } header: {
                Text("外观与画廊")
            } footer: {
                Text("每个文件夹会记住各自偏好的视图；分享多版本素材时默认发送主版本。")
            }

            // 3. Quick Look Preview Mode, Auto-Play & Per-Format Rules
            Section {
                Picker(
                    "默认预览模式",
                    selection: Binding(
                        get: { store.quickLookPreferences.globalMode },
                        set: { store.quickLookPreferences.globalMode = $0 }
                    )
                ) {
                    ForEach(QuickLookPreviewMode.allCases) { mode in
                        Text(mode.mobileTitle).tag(mode)
                    }
                }

                Toggle("打开视频时自动播放", isOn: $store.autoPlayVideo)
                    .tint(activeAccent)

                NavigationLink(value: MobileSettingsRoute.quickLookFormatRules) {
                    HStack {
                        Text("按格式自定义预览模式")
                        Spacer()
                        Text(store.customizedQuickLookFormatCount == 0 ? "默认" : "已自定义 \(store.customizedQuickLookFormatCount) 项")
                            .font(MobileTheme.text(.body).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("快速预览")
            } footer: {
                Text("iPad 影院模式收起右侧信息栏并铺满舞台，iPhone 影院模式隐藏顶栏与底栏；在详情页手动切换只在本次浏览中生效。关闭自动播放时，视频停在首帧，不会打断正在播放的音乐。")
            }

            // 4. Local Storage & Offline Cache
            Section {
                metricRow("缩略图缓存", MobileFormatters.byteCount(store.cacheStats.thumbnailBytes))
                metricRow(
                    "已缓存原图（\(store.cacheStats.cachedOriginalCount) 项）",
                    MobileFormatters.byteCount(store.cacheStats.originalCacheBytes)
                )
                metricRow(
                    "离线置顶原图（\(store.cacheStats.pinnedAssetCount) 项）",
                    MobileFormatters.byteCount(store.cacheStats.pinnedOfflineBytes)
                )

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("原图缓存上限")
                        Spacer()
                        Text("\(String(format: "%.1f", cacheBudgetGB)) GB")
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $cacheBudgetGB, in: 1...16, step: 0.5) { editing in
                        if !editing {
                            Task { await store.updateCacheBudget(gigabytes: cacheBudgetGB) }
                        }
                    }
                    .tint(MobileTheme.accent(for: colorScheme))
                }

                Button("清理可回收缓存") {
                    MobileHaptics.light()
                    Task { await store.evictCacheNow() }
                }

                metricRow(
                    "已下载视频（\(store.cacheStats.downloadedVideoCount) 项）",
                    MobileFormatters.byteCount(store.cacheStats.downloadedVideoBytes)
                )
                metricRow(
                    "可回收视频（\(store.cacheStats.reclaimableVideoCount) 项）",
                    MobileFormatters.byteCount(store.cacheStats.reclaimableVideoBytes)
                )

                Button {
                    MobileHaptics.light()
                    Task { await store.releaseAllDownloadedVideoCache(includePinned: false) }
                } label: {
                    HStack {
                        Text("释放可回收视频")
                        if store.isManagingVideoCache {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(store.isManagingVideoCache || store.cacheStats.reclaimableVideoCount == 0)

                if !store.downloadedVideoCacheItems.isEmpty {
                    NavigationLink(value: MobileSettingsRoute.downloadedVideos) {
                        HStack {
                            Text("管理已下载视频")
                            Spacer()
                            Text("\(store.downloadedVideoCacheItems.count) 项")
                                .font(MobileTheme.text(.body).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("存储与离线缓存")
            } footer: {
                Text("缩略图常驻本机实现瞬开翻找，高清原图按需拉取并自动按上限回收；已置顶离线原图永不自动清理。下载到书签的视频默认是临时缓存，释放后书签还原为在线播放，标签、备注与片段都会保留。")
            }

            // 5. Video Platform Accounts (Keychain-only cookies; no desktop toolchain on iOS)
            Section {
                ForEach(VideoAuthPlatform.allCases) { platform in
                    let status = store.videoAuthStatus(for: platform)
                    HStack(spacing: 10) {
                        Circle()
                            .fill(status.signedIn ? MobileTheme.positive(for: colorScheme) : MobileTheme.tertiaryInk(for: colorScheme))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(platform.displayName)
                                .font(.system(size: 15, weight: .medium))
                            Text(status.mobileSummary)
                                .font(.system(size: 12))
                                .foregroundStyle(
                                    status.signedIn
                                        ? MobileTheme.positive(for: colorScheme)
                                        : MobileTheme.secondaryInk(for: colorScheme)
                                )
                                .lineLimit(2)
                        }
                        Spacer(minLength: 6)
                        if status.signedIn {
                            Menu {
                                Button("重新登录", systemImage: "arrow.clockwise") {
                                    activeVideoLoginPlatform = platform
                                }
                                Button("退出登录", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                                    pendingSignOutPlatform = platform
                                }
                            } label: {
                                Text("管理")
                                    .font(.system(size: 13.5, weight: .medium))
                            }
                            .disabled(store.isUpdatingVideoAuth)
                        } else {
                            Button("登录") {
                                activeVideoLoginPlatform = platform
                            }
                            .font(.system(size: 13.5, weight: .semibold))
                            .disabled(store.isUpdatingVideoAuth)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("视频平台账号")
            } footer: {
                Text("在官方页面登录，凭据只加密保存在本机钥匙串，不随云盘同步。登录 Bilibili 可下载更高清晰度，不会绕过任何平台验证。")
            }

            // 6. Quick Capture Tips
            Section {
                Picker("本地文件导入方式", selection: $store.localImportMode) {
                    ForEach(LocalImportMode.allCases, id: \.self) { mode in
                        Text(mode.localizedTitle).tag(mode)
                    }
                }
                Picker("改标题时同时重命名文件", selection: $store.renameFileWithTitle) {
                    Text("每次询问").tag(MobileAppStore.RenameFileWithTitle.ask)
                    Text("总是").tag(MobileAppStore.RenameFileWithTitle.always)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Label("支持系统「分享面板」随手收藏", systemImage: "square.and.arrow.up.on.square")
                        .font(.system(size: 14, weight: .semibold))
                    Text("在小红书、X、Safari 或系统相册中点击「分享 → 存到 Charkle」，打开应用后自动完成解析入库并同步到已连接的全部云端后端。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                }
                .padding(.vertical, 3)

                if store.assets.isEmpty {
                    Button("载入精选示例素材库") {
                        Task { await store.seedSampleLibrary() }
                    }
                }
            } header: {
                Text("采集与快捷使用")
            } footer: {
                Text("移动：导入成功后，原文件移到「最近删除」")
            }

            // 7. About Charkle
            Section("关于") {
                metricRow("版本", appVersionSummary)
                metricRow("文件夹 / 情绪板", "\(store.folders.count) 个文件夹 / \(store.boards.count) 个情绪板")
            }
        }
        .charkleScrollEdgeSoft(for: .bottom)
        .charkleMinimizeDockOnScroll(enabled: !showDoneButton)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(showDoneButton ? .inline : .large)
        .navigationDestination(for: MobileSettingsRoute.self) { route in
            switch route {
            case .sync:
                GoogleDriveSyncSettingsView(
                    store: store,
                    showDoneButton: false,
                    includeStorageAndTips: false
                )
            case .quickLookFormatRules:
                MobileQuickLookFormatRulesView(store: store)
            case .downloadedVideos:
                MobileDownloadedVideosView(store: store)
            case .aiTagging:
                MobileAITaggingSettingsView(store: store)
            }
        }
        .toolbar {
            if showDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear {
            cacheBudgetGB = max(1.0, min(16.0, Double(store.cacheStats.budgetBytes) / 1_073_741_824.0))
            Task { await store.loadSyncAndStorageState() }
        }
        .sheet(item: $activeVideoLoginPlatform) { platform in
            MobileVideoPlatformLoginSheet(store: store, platform: platform)
        }
        .confirmationDialog(
            "退出 \(pendingSignOutPlatform?.displayName ?? "") 登录？",
            isPresented: Binding(
                get: { pendingSignOutPlatform != nil },
                set: { if !$0 { pendingSignOutPlatform = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("退出并清除本机凭据", role: .destructive) {
                if let platform = pendingSignOutPlatform {
                    pendingSignOutPlatform = nil
                    Task { await store.signOutVideoPlatform(platform) }
                }
            }
            Button("取消", role: .cancel) { pendingSignOutPlatform = nil }
        }
        .onChange(of: store.cacheStats.budgetBytes) { _, bytes in
            cacheBudgetGB = max(1.0, min(16.0, Double(bytes) / 1_073_741_824.0))
        }
    }

    private func metricRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .font(.system(size: 13.5).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Per-Format Preview Rules (8 Formats)

/// Each of the 8 formats can follow the default mode or force standard / cinema preview.
struct MobileQuickLookFormatRulesView: View {
    @Bindable var store: MobileAppStore

    var body: some View {
        Form {
            Section {
                ForEach(QuickLookFormatKey.allCases) { format in
                    Picker(
                        format.displayTitle,
                        selection: Binding(
                            get: { store.quickLookPreferences.rule(for: format) },
                            set: { store.setQuickLookRule($0, for: format) }
                        )
                    ) {
                        ForEach(QuickLookFormatRule.allCases) { rule in
                            Text(rule.mobileTitle).tag(rule)
                        }
                    }
                }
            } footer: {
                Text("当前默认：\(store.quickLookPreferences.globalMode.mobileTitle)。「跟随默认」的格式使用上一页设置的默认预览模式。")
            }

            Section {
                Button("全部恢复跟随默认") {
                    MobileHaptics.light()
                    store.resetQuickLookFormatRules()
                }
                .disabled(store.customizedQuickLookFormatCount == 0)
            }
        }
        .navigationTitle("按格式预览")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Downloaded Bookmark Videos

/// Every bookmark video downloaded to this device: size, storage mode (temporary cache or kept offline),
/// toggle offline retention, and release one at a time back to an online bookmark.
struct MobileDownloadedVideosView: View {
    @Bindable var store: MobileAppStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource

    var body: some View {
        List {
            Section {
                ForEach(store.downloadedVideoCacheItems) { item in
                    row(for: item)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                release(item)
                            } label: {
                                Label("释放", systemImage: "icloud.and.arrow.up")
                            }
                        }
                }
            } footer: {
                Text("释放后书签还原为在线播放，标签、备注与片段都会保留；正在播放的视频会跳过，稍后再释放。")
            }
        }
        .overlay {
            if store.downloadedVideoCacheItems.isEmpty {
                ContentUnavailableView("没有已下载的视频", systemImage: "film", description: Text("在视频书签详情中点「下载到本地」后会出现在这里。"))
            }
        }
        .navigationTitle("已下载视频")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refreshVideoCacheState() }
    }

    private func row(for item: DownloadedVideoCacheItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title)
                .font(MobileTheme.text(.body, weight: .semibold))
                .lineLimit(2)
            HStack(spacing: 8) {
                Text(details(for: item))
                    .font(MobileTheme.text(.caption).monospacedDigit())
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(item.pinnedOffline ? "离线保留" : "临时缓存")
                    .font(MobileTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(item.pinnedOffline ? MobileTheme.positive(for: colorScheme) : MobileTheme.secondaryInk(for: colorScheme))
            }
            HStack(spacing: 12) {
                Toggle("离线保留", isOn: Binding(
                    get: { item.pinnedOffline },
                    set: { next in
                        Task { await store.setDownloadedVideoPinnedOffline(assetID: item.assetID, pinned: next) }
                    }
                ))
                .tint(MobileTheme.accent(for: colorScheme, source: accentSource))
                .font(MobileTheme.text(.body))

                Button("释放") {
                    release(item)
                }
                .buttonStyle(MobileButtonStyle(.standard, size: .sm))
                .disabled(store.isManagingVideoCache)
            }
        }
        .padding(.vertical, 4)
    }

    private func details(for item: DownloadedVideoCacheItem) -> String {
        var parts: [String] = []
        if !item.platformLabel.isEmpty {
            parts.append(item.platformLabel)
        }
        parts.append(MobileFormatters.byteCount(item.fileSizeBytes))
        if let duration = item.durationSeconds, duration > 0 {
            parts.append(VideoFrameCapture.formattedTimestamp(duration))
        }
        if item.clipCount > 0 {
            parts.append("\(item.clipCount) 个片段")
        }
        return parts.joined(separator: "，")
    }

    private func release(_ item: DownloadedVideoCacheItem) {
        MobileHaptics.light()
        let id = item.assetID
        Task { await store.releaseBookmarkLocalVideos(assetIDs: [id], forcePinned: true) }
    }
}
