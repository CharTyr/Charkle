import AppKit
import CharkleCore
import SwiftUI

/// Tab 6: AI 智能 (AI) — Unified AI pane covering built-in offline Apple Vision capabilities,
/// Cloud AI providers (ChatGPT Subscription / Gemini / Custom API with presets & live test),
/// TypeSafe visual enhancement (human-labeled), and compact usage summary with detail sheet.
public struct AISettingsPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource

    public let syncAndAI: SyncAndAIStore

    @State private var draftAIConfig: AIProviderConfig = AIProviderConfig()
    @State private var draftTypeSafeConfig: TypeSafeExperimentalConfig = TypeSafeExperimentalConfig()
    @State private var didLoadDraft: Bool = false

    @State private var showCloudConfigSheet: Bool = false
    @State private var apiKeyInput: String = ""
    @State private var showGeminiAdvanced: Bool = false

    @State private var showTypeSafeSheet: Bool = false
    @State private var typeSafeKeyInput: String = ""
    @State private var showTypeSafeEndpoint: Bool = false

    @State private var showUsageSheet: Bool = false

    private struct CustomEndpointPreset: Identifiable {
        let id: String
        let label: String
        let format: CustomAIEndpointFormat
        let baseURL: String
        let chatModel: String
        let embeddingModel: String
    }

    private static let customPresets: [CustomEndpointPreset] = [
        CustomEndpointPreset(
            id: "openai",
            label: "OpenAI",
            format: .openAIChatCompletions,
            baseURL: "https://api.openai.com/v1",
            chatModel: "gpt-4.1-mini",
            embeddingModel: "text-embedding-3-small"
        ),
        CustomEndpointPreset(
            id: "anthropic",
            label: "Claude",
            format: .anthropicMessages,
            baseURL: "https://api.anthropic.com",
            chatModel: "claude-sonnet-4-5",
            embeddingModel: ""
        ),
        CustomEndpointPreset(
            id: "openrouter",
            label: "OpenRouter",
            format: .openAIChatCompletions,
            baseURL: "https://openrouter.ai/api/v1",
            chatModel: "google/gemini-2.5-flash",
            embeddingModel: ""
        ),
        CustomEndpointPreset(
            id: "deepseek",
            label: "DeepSeek",
            format: .openAIChatCompletions,
            baseURL: "https://api.deepseek.com/v1",
            chatModel: "deepseek-chat",
            embeddingModel: ""
        ),
        CustomEndpointPreset(
            id: "ollama",
            label: "Ollama 本地",
            format: .openAIChatCompletions,
            baseURL: "http://localhost:11434/v1",
            chatModel: "qwen2.5vl:7b",
            embeddingModel: "nomic-embed-text"
        )
    ]

    public init(syncAndAI: SyncAndAIStore) {
        self.syncAndAI = syncAndAI
    }

    private var isCloudProviderReady: Bool {
        switch draftAIConfig.provider {
        case .disabled:
            return false
        case .chatGPTSubscription:
            return syncAndAI.chatGPTSession.status == .connected && syncAndAI.chatGPTSession.sharingEnabled
        case .gemini:
            return syncAndAI.hasStoredAIKey
        case .openAICompatible:
            let hasBase = !draftAIConfig.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isLocalHost = draftAIConfig.baseURL.lowercased().contains("localhost") || draftAIConfig.baseURL.contains("127.0.0.1")
            return hasBase && (syncAndAI.hasStoredAIKey || isLocalHost)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            cloudIntelligenceSection
            visualEnhancementSection
            usageSummarySection
        }
        .onAppear {
            draftAIConfig = syncAndAI.aiConfig
            draftTypeSafeConfig = syncAndAI.typeSafeConfig
            didLoadDraft = true
        }
        .onChange(of: syncAndAI.aiConfig) { _, latest in
            draftAIConfig = latest
        }
        .onChange(of: syncAndAI.typeSafeConfig) { _, latest in
            draftTypeSafeConfig = latest
        }
        .sheet(isPresented: $showCloudConfigSheet) {
            cloudAIConfigSheet
        }
        .onChange(of: showCloudConfigSheet) { wasOpen, isOpen in
            if isOpen {
                syncAndAI.errorMessage = nil
                syncAndAI.statusMessage = nil
            } else if wasOpen {
                draftAIConfig = syncAndAI.aiConfig
                apiKeyInput = ""
            }
        }
        .sheet(isPresented: $showTypeSafeSheet) {
            typeSafeConfigSheet
        }
        .onChange(of: showTypeSafeSheet) { wasOpen, isOpen in
            if isOpen {
                syncAndAI.errorMessage = nil
                syncAndAI.statusMessage = nil
            } else if wasOpen {
                draftTypeSafeConfig = syncAndAI.typeSafeConfig
                typeSafeKeyInput = ""
            }
        }
        .sheet(isPresented: $showUsageSheet) {
            usageDetailSheet
        }
    }

    // MARK: - Cloud AI Section

    private var cloudIntelligenceSection: some View {
        SettingsSection("云端模型") {
            if !isCloudProviderReady {
                SettingsRow(
                    title: cloudDisconnectedTitle,
                    subtitleColor: draftAIConfig.provider == .disabled ? .secondary : SettingsPalette.warningInk(for: colorScheme)
                ) {
                    HStack(spacing: 8) {
                        Button("配置 API…") {
                            if draftAIConfig.provider == .disabled || draftAIConfig.provider == .chatGPTSubscription {
                                draftAIConfig.provider = .gemini
                                applySmartAIDefaults(for: .gemini, format: draftAIConfig.customEndpointFormat)
                            }
                            apiKeyInput = ""
                            showCloudConfigSheet = true
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()

                        Button {
                            Task {
                                let reconsent = syncAndAI.chatGPTSession.status == .connected && !syncAndAI.chatGPTSession.sharingEnabled
                                if await syncAndAI.signInWithChatGPT(reconsent: reconsent, switchAccount: false) {
                                    draftAIConfig = syncAndAI.aiConfig
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if syncAndAI.isSigningInChatGPT {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    SettingsHelpers.chatGPTBrandMark(
                                        size: 13.5,
                                        color: CharkleTheme.accentButtonForeground(for: colorScheme, source: accentSource)
                                    )
                                }
                                Text(syncAndAI.isSigningInChatGPT ? "授权中…" : "ChatGPT 登录")
                            }
                        }
                        .buttonStyle(SettingsPrimaryButtonStyle())
                        .fixedSize()
                        .disabled(syncAndAI.isSigningInChatGPT)
                    }
                }
            } else {
                SettingsRow(
                    title: cloudConnectedTitle,
                    subtitle: cloudConnectedSubtitle,
                    subtitleColor: SettingsPalette.positiveInk(for: colorScheme)
                ) {
                    HStack(spacing: 8) {
                        Button {
                            let cfg = draftAIConfig
                            Task { _ = await syncAndAI.testAIConnection(config: cfg, apiKey: nil) }
                        } label: {
                            HStack(spacing: 5) {
                                if syncAndAI.isTestingAI { ProgressView().controlSize(.mini) }
                                Text(syncAndAI.isTestingAI ? "测试中…" : "测试连接")
                            }
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                        .disabled(syncAndAI.isTestingAI)

                        Button("更改配置…") {
                            apiKeyInput = ""
                            showCloudConfigSheet = true
                        }
                        .buttonStyle(SettingsPrimaryButtonStyle())
                        .fixedSize()
                    }
                }
            }

            if draftAIConfig.provider != .disabled {
                SettingsCardDivider()

                SettingsRow(
                    title: "导入时自动分析"
                ) {
                    Toggle("", isOn: $draftAIConfig.autoAnalyzeOnImport)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .onChange(of: draftAIConfig.autoAnalyzeOnImport) { _, _ in
                            persistAIConfigIfReady()
                        }
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "仅上传预览图"
                ) {
                    Toggle("", isOn: $draftAIConfig.sendThumbnailsToCloud)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .onChange(of: draftAIConfig.sendThumbnailsToCloud) { _, _ in
                            persistAIConfigIfReady()
                        }
                }
            }
        }
    }

    // MARK: - Visual Enhancement Section (TypeSafe)

    private var visualEnhancementSection: some View {
        let enabledCapabilitiesCount = [
            draftTypeSafeConfig.enableMoodboardFocusCrop,
            draftTypeSafeConfig.enableAutoCleanCrop,
            draftTypeSafeConfig.enableSubjectPalette,
            draftTypeSafeConfig.enableSemanticSearch,
            draftTypeSafeConfig.enableInboxSmartTriage,
            draftTypeSafeConfig.enableCuratorVisualRerank,
            draftTypeSafeConfig.enableClosedSetTagging
        ].filter { $0 }.count

        return SettingsSection("视觉定位") {
            SettingsRow(
                title: "启用视觉定位"
            ) {
                Toggle("", isOn: $draftTypeSafeConfig.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: draftTypeSafeConfig.enabled) { _, _ in
                        persistTypeSafeConfigIfReady()
                    }
            }

            if draftTypeSafeConfig.enabled {
                SettingsCardDivider()

                SettingsRow(
                    title: "TypeSafe",
                    subtitle: syncAndAI.hasStoredTypeSafeKey
                        ? "\(draftTypeSafeConfig.model)，已启用 \(enabledCapabilitiesCount)/7 项"
                        : "未配置密钥",
                    subtitleColor: syncAndAI.hasStoredTypeSafeKey
                        ? SettingsPalette.positiveInk(for: colorScheme)
                        : SettingsPalette.warningInk(for: colorScheme)
                ) {
                    HStack(spacing: 8) {
                        if syncAndAI.hasStoredTypeSafeKey {
                            Button {
                                let cfg = draftTypeSafeConfig
                                Task { _ = await syncAndAI.testTypeSafeConnection(config: cfg, apiKey: nil) }
                            } label: {
                                HStack(spacing: 5) {
                                    if syncAndAI.isTestingTypeSafe { ProgressView().controlSize(.mini) }
                                    Text(syncAndAI.isTestingTypeSafe ? "测试中…" : "测试连接")
                                }
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                            .disabled(syncAndAI.isTestingTypeSafe)
                        }

                        Button("配置…") {
                            typeSafeKeyInput = ""
                            showTypeSafeSheet = true
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                    }
                }
            }
        }
    }

    // MARK: - Usage Summary Section

    private var usageSummarySection: some View {
        let usage = syncAndAI.aiUsage
        let todayTotal = usage.standard.todayRequests + usage.jev.todayRequests
        let allTotalTokens = usage.standard.totalTokens + usage.jev.totalTokens

        return SettingsSection("用量统计") {
            SettingsRow(
                title: usage.totalRequests > 0
                    ? "今日 \(todayTotal) 次，累计 \(usage.totalRequests) 次"
                    : "暂无调用记录",
                subtitle: usage.totalRequests > 0
                    ? "\(CloudAIUsageSummary.formatTokenCount(allTotalTokens)) tokens"
                    : nil
            ) {
                Button("查看明细") {
                    syncAndAI.refreshAIUsage()
                    showUsageSheet = true
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .fixedSize()
            }
        }
    }

    // MARK: - Sheet 1: Cloud AI Provider Configuration

    private var cloudAIConfigSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("云端模型配置")
                .font(CharkleTheme.text(.headline, weight: .semibold))

            SettingsSheetFeedbackBanner(syncAndAI: syncAndAI)

            Picker("服务商", selection: $draftAIConfig.provider) {
                Text("关闭").tag(CloudAIProviderKind.disabled)
                Text("ChatGPT").tag(CloudAIProviderKind.chatGPTSubscription)
                Text("Gemini").tag(CloudAIProviderKind.gemini)
                Text("自定义 API").tag(CloudAIProviderKind.openAICompatible)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: draftAIConfig.provider) { _, newProvider in
                applySmartAIDefaults(for: newProvider, format: draftAIConfig.customEndpointFormat)
                Task {
                    await syncAndAI.refreshAIKeyPresence(for: newProvider)
                }
            }

            switch draftAIConfig.provider {
            case .disabled:
                Text("仅使用本机离线能力")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.secondary)

            case .chatGPTSubscription:
                chatGPTConfigContent

            case .gemini:
                geminiConfigContent

            case .openAICompatible:
                customAPIConfigContent
            }

            HStack {
                Button("取消") {
                    draftAIConfig = syncAndAI.aiConfig
                    apiKeyInput = ""
                    showCloudConfigSheet = false
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)

                Spacer()

                if draftAIConfig.provider != .disabled {
                    Button {
                        let cfg = draftAIConfig
                        let keyDraft = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            _ = await syncAndAI.testAIConnection(
                                config: cfg,
                                apiKey: keyDraft.isEmpty ? nil : keyDraft
                            )
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if syncAndAI.isTestingAI { ProgressView().controlSize(.mini) }
                            Text(syncAndAI.isTestingAI ? "测试中…" : "测试连接")
                        }
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .disabled(syncAndAI.isTestingAI)
                }

                Button("保存") {
                    let cfg = draftAIConfig
                    let keyToSave = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        await syncAndAI.saveAIConfig(cfg, apiKey: keyToSave.isEmpty ? nil : keyToSave)
                        apiKeyInput = ""
                        showCloudConfigSheet = false
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 540)
    }

    @ViewBuilder
    private var chatGPTConfigContent: some View {
        let session = syncAndAI.chatGPTSession
        VStack(alignment: .leading, spacing: 12) {
            if session.status == .connected {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(SettingsPalette.subtleFill(for: colorScheme))
                            .frame(width: 36, height: 36)
                        SettingsHelpers.chatGPTBrandMark(size: 18, color: .primary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(session.displayName)
                                .font(CharkleTheme.text(.body, weight: .semibold))
                            SettingsStatusBadge(
                                session.sharingEnabled ? "已授权" : "待授权",
                                tint: session.sharingEnabled
                                    ? SettingsPalette.positiveInk(for: colorScheme)
                                    : SettingsPalette.warningInk(for: colorScheme)
                            )
                        }
                        if let email = session.email {
                            Text(email)
                                .font(CharkleTheme.text(.caption))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()

                    if !session.sharingEnabled {
                        Button("重新授权") {
                            Task {
                                if await syncAndAI.signInWithChatGPT(reconsent: true, switchAccount: false) {
                                    draftAIConfig = syncAndAI.aiConfig
                                }
                            }
                        }
                        .buttonStyle(SettingsPrimaryButtonStyle())
                        .disabled(syncAndAI.isSigningInChatGPT)
                    } else {
                        Button("用量") {
                            NSWorkspace.shared.open(ChatGPTSignInClient.usageSettingsURL)
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                    }

                    Button("断开连接") {
                        Task { await syncAndAI.disconnectChatGPT(resetRegistration: false) }
                    }
                    .buttonStyle(SettingsDestructiveButtonStyle())
                }
                .padding(12)
                .background(SettingsPalette.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous))

                if session.sharingEnabled {
                    HStack(spacing: 8) {
                        Text("模型")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                        Spacer()
                        if !syncAndAI.chatGPTModels.isEmpty {
                            Picker("", selection: $draftAIConfig.chatModel) {
                                ForEach(syncAndAI.chatGPTModels) { model in
                                    Text(model.displayName).tag(model.slug)
                                }
                                if !draftAIConfig.chatModel.isEmpty
                                    && !syncAndAI.chatGPTModels.contains(where: { $0.slug == draftAIConfig.chatModel }) {
                                    Text(draftAIConfig.chatModel).tag(draftAIConfig.chatModel)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                        } else {
                            TextField("gpt-5.4-mini", text: $draftAIConfig.chatModel)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 220)
                        }

                        Button {
                            Task { await syncAndAI.refreshChatGPTModels(quiet: false) }
                        } label: {
                            if syncAndAI.isLoadingChatGPTModels {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11.5))
                            }
                        }
                        .accessibilityLabel("刷新模型列表")
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .disabled(syncAndAI.isLoadingChatGPTModels)
                    }

                    HStack {
                        Spacer()
                        Button("切换账号…") {
                            Task {
                                if await syncAndAI.signInWithChatGPT(reconsent: false, switchAccount: true) {
                                    draftAIConfig = syncAndAI.aiConfig
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    SettingsHelpers.chatGPTBrandMark(size: 20, color: .primary)
                    Text(session.status == .reauthRequired ? "ChatGPT 登录已过期" : "ChatGPT 订阅账号")
                        .font(CharkleTheme.text(.body, weight: .semibold))
                    Spacer()
                    Button(syncAndAI.isSigningInChatGPT ? "授权中…" : "登录") {
                        Task {
                            if await syncAndAI.signInWithChatGPT(reconsent: false, switchAccount: false) {
                                draftAIConfig = syncAndAI.aiConfig
                            }
                        }
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .disabled(syncAndAI.isSigningInChatGPT)
                }
                .padding(12)
                .background(SettingsPalette.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous))
            }
        }
    }

    private var geminiConfigContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("API 密钥")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Link(destination: SettingsHelpers.geminiKeyURL) {
                        HStack(spacing: 3) {
                            Text("获取密钥")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .font(CharkleTheme.text(.caption, weight: .medium))
                    }
                }
                SecureField(
                    syncAndAI.hasStoredAIKey ? "••••••••（留空不变）" : "AIza…",
                    text: $apiKeyInput
                )
                .textFieldStyle(.roundedBorder)
            }

            CharkleDisclosureGroup(isExpanded: $showGeminiAdvanced) {
                VStack(alignment: .leading, spacing: 8) {
                    sheetField("服务地址") {
                        TextField("https://generativelanguage.googleapis.com", text: $draftAIConfig.baseURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    sheetField("模型") {
                        TextField("gemini-2.5-flash", text: $draftAIConfig.chatModel)
                            .textFieldStyle(.roundedBorder)
                    }
                    sheetField("向量模型") {
                        TextField("gemini-embedding-001", text: $draftAIConfig.embeddingModel)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("高级参数")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var customAPIConfigContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("预设")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(Self.customPresets) { preset in
                        Button(preset.label) {
                            draftAIConfig.customEndpointFormat = preset.format
                            draftAIConfig.baseURL = preset.baseURL
                            draftAIConfig.chatModel = preset.chatModel
                            draftAIConfig.embeddingModel = preset.embeddingModel
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                    }
                }
            }

            sheetField("接口格式") {
                Picker("", selection: $draftAIConfig.customEndpointFormat) {
                    ForEach(CustomAIEndpointFormat.allCases, id: \.self) { fmt in
                        Text(fmt.localizedLabel).tag(fmt)
                    }
                }
                .labelsHidden()
                .onChange(of: draftAIConfig.customEndpointFormat) { _, newFmt in
                    applySmartAIDefaults(for: .openAICompatible, format: newFmt)
                }
            }

            sheetField("服务地址") {
                TextField(draftAIConfig.customEndpointFormat.defaultBaseURL, text: $draftAIConfig.baseURL)
                    .textFieldStyle(.roundedBorder)
            }

            sheetField("API 密钥") {
                SecureField(
                    syncAndAI.hasStoredAIKey ? "••••••••（留空不变）" : "可选（本地 Ollama 留空）",
                    text: $apiKeyInput
                )
                .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 10) {
                sheetField("模型") {
                    TextField(draftAIConfig.customEndpointFormat.defaultChatModel, text: $draftAIConfig.chatModel)
                        .textFieldStyle(.roundedBorder)
                }
                if draftAIConfig.customEndpointFormat.supportsEmbeddings {
                    sheetField("向量模型（可选）") {
                        TextField("text-embedding-3-small", text: $draftAIConfig.embeddingModel)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
        }
    }

    // MARK: - Sheet 2: TypeSafe Visual Enhancement Configuration

    private var typeSafeConfigSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("视觉定位配置")
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                Spacer()
                Link(destination: SettingsHelpers.typeSafeHomeURL) {
                    HStack(spacing: 3) {
                        Text("获取密钥")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(CharkleTheme.text(.caption, weight: .medium))
                }
            }

            SettingsSheetFeedbackBanner(syncAndAI: syncAndAI)

            sheetField("API 密钥") {
                SecureField(
                    syncAndAI.hasStoredTypeSafeKey ? "••••••••（留空不变）" : "apikey_…",
                    text: $typeSafeKeyInput
                )
                .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 12) {
                sheetField("模型") {
                    HStack(spacing: 6) {
                        TextField("jev-latest", text: $draftTypeSafeConfig.model)
                            .textFieldStyle(.roundedBorder)
                        if !syncAndAI.typeSafeModels.isEmpty {
                            Menu {
                                ForEach(syncAndAI.typeSafeModels) { item in
                                    Button(item.name) {
                                        draftTypeSafeConfig.model = item.name
                                    }
                                }
                            } label: {
                                CharkleDropdownChevron(size: 10)
                                    .frame(width: 24, height: 24)
                            }
                            .menuStyle(.button)
                            .buttonStyle(CharkleMenuTriggerButtonStyle())
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .frame(width: 24)
                        }
                    }
                }

                sheetField("切边保护（\(Int((draftTypeSafeConfig.minConfidence * 100).rounded()))%）") {
                    Slider(value: $draftTypeSafeConfig.minConfidence, in: 0.30...0.90, step: 0.05)
                }
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    scenarioToggle(
                        title: "情绪板语义裁切",
                        isOn: $draftTypeSafeConfig.enableMoodboardFocusCrop
                    )
                    SettingsCardDivider()
                    scenarioToggle(
                        title: "截图自动去边",
                        isOn: $draftTypeSafeConfig.enableAutoCleanCrop
                    )
                    SettingsCardDivider()
                    scenarioToggle(
                        title: "主体取色与指物批注",
                        isOn: Binding(
                            get: { draftTypeSafeConfig.enableSubjectPalette },
                            set: { newVal in
                                draftTypeSafeConfig.enableSubjectPalette = newVal
                                draftTypeSafeConfig.enablePinpointAnnotations = newVal
                            }
                        )
                    )
                    SettingsCardDivider()
                    scenarioToggle(
                        title: "语义搜索精排",
                        isOn: $draftTypeSafeConfig.enableSemanticSearch
                    )
                    SettingsCardDivider()
                    scenarioToggle(
                        title: "收件箱自动分类",
                        isOn: $draftTypeSafeConfig.enableInboxSmartTriage
                    )
                    SettingsCardDivider()
                    scenarioToggle(
                        title: "情绪板候选精排",
                        isOn: $draftTypeSafeConfig.enableCuratorVisualRerank
                    )
                    SettingsCardDivider()
                    scenarioToggle(
                        title: "自动打标",
                        isOn: $draftTypeSafeConfig.enableClosedSetTagging
                    )
                    if draftTypeSafeConfig.enableClosedSetTagging {
                        SettingsCardDivider()
                        scenarioToggle(
                            title: "高置信度自动应用",
                            isOn: $draftTypeSafeConfig.autoApplyHighConfidenceTags
                        )
                        if draftTypeSafeConfig.autoApplyHighConfidenceTags {
                            HStack(spacing: 10) {
                                Text("标签置信度")
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                                Slider(value: $draftTypeSafeConfig.highConfidenceTagThreshold, in: 0.70...0.95, step: 0.02)
                                Text("\(Int((draftTypeSafeConfig.highConfidenceTagThreshold * 100).rounded()))%")
                                    .font(CharkleTheme.text(.caption, weight: .semibold).monospacedDigit())
                                    .frame(width: 38, alignment: .trailing)
                            }
                            .padding(.horizontal, 12)
                            .padding(.bottom, 10)
                        }
                    }
                }
                .background(
                    SettingsPalette.subtleFill(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                        .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                )
                .charkleCleanScrollbars(hidden: false)
            }
            .frame(maxHeight: 280)

            CharkleDisclosureGroup(isExpanded: $showTypeSafeEndpoint) {
                sheetField("服务地址") {
                    TextField("https://api.typesafe.ai", text: $draftTypeSafeConfig.baseURL)
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.top, 6)
            } label: {
                Text("自定义地址")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("取消") {
                    draftTypeSafeConfig = syncAndAI.typeSafeConfig
                    typeSafeKeyInput = ""
                    showTypeSafeSheet = false
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    let keyDraft = typeSafeKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cfg = draftTypeSafeConfig
                    Task {
                        _ = await syncAndAI.testTypeSafeConnection(
                            config: cfg,
                            apiKey: keyDraft.isEmpty ? nil : keyDraft
                        )
                    }
                } label: {
                    HStack(spacing: 5) {
                        if syncAndAI.isTestingTypeSafe { ProgressView().controlSize(.mini) }
                        Text(syncAndAI.isTestingTypeSafe ? "测试中…" : "测试连接")
                    }
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .disabled(syncAndAI.isTestingTypeSafe)

                Button("保存") {
                    let keyDraft = typeSafeKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cfg = draftTypeSafeConfig
                    Task {
                        await syncAndAI.saveTypeSafeConfig(cfg, apiKey: keyDraft.isEmpty ? nil : keyDraft)
                        typeSafeKeyInput = ""
                        showTypeSafeSheet = false
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func scenarioToggle(title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(CharkleTheme.text(.body, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Sheet 3: Usage Detail Sheet

    private var usageDetailSheet: some View {
        let usage = syncAndAI.aiUsage
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("用量明细")
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                Spacer()
                if usage.totalRequests > 0 {
                    Button("全部清零") {
                        syncAndAI.resetAIUsage(category: nil)
                    }
                    .buttonStyle(SettingsDestructiveButtonStyle())
                }
            }

            usageBucketCard(
                title: "云端模型",
                bucket: usage.standard,
                onReset: { syncAndAI.resetAIUsage(category: .standard) }
            )

            usageBucketCard(
                title: "视觉定位（TypeSafe）",
                bucket: usage.jev,
                onReset: { syncAndAI.resetAIUsage(category: .jev) }
            )

            HStack {
                Spacer()
                Button("完成") {
                    showUsageSheet = false
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    private func usageBucketCard(
        title: String,
        bucket: CloudAIUsageBucket,
        onReset: @escaping () -> Void
    ) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title)
                        .font(CharkleTheme.text(.body, weight: .semibold))
                    Spacer()
                    if bucket.totalRequests > 0 {
                        Button("清零", action: onReset)
                            .buttonStyle(SettingsSecondaryButtonStyle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                SettingsCardDivider()

                HStack(spacing: 0) {
                    metricCell("今日", value: "\(bucket.todayRequests) 次", detail: "Token \(CloudAIUsageSummary.formatTokenCount(bucket.todayTotalTokens))")
                    CharkleHairlineDivider(axis: .vertical)
                        .frame(height: 40)
                    metricCell("累计", value: "\(bucket.totalRequests) 次", detail: bucket.lastModel ?? "—")
                    CharkleHairlineDivider(axis: .vertical)
                        .frame(height: 40)
                    metricCell("Tokens", value: CloudAIUsageSummary.formatTokenCount(bucket.totalTokens), detail: "入 \(CloudAIUsageSummary.formatTokenCount(bucket.totalInputTokens)) / 出 \(CloudAIUsageSummary.formatTokenCount(bucket.totalOutputTokens))")
                }
                .padding(.vertical, 10)

                SettingsCardDivider()

                Group {
                    if let usedAt = bucket.lastUsedAt {
                        let provider = bucket.lastProviderLabel ?? title
                        let modelPart = bucket.lastModel.map { " (\($0))" } ?? ""
                        Text("最近：\(provider)\(modelPart)，\(SettingsHelpers.relativeTimeText(usedAt))")
                    } else {
                        Text("暂无调用记录")
                    }
                }
                .font(CharkleTheme.text(.caption))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
    }

    private func metricCell(_ title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(CharkleTheme.text(.caption, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(CharkleTheme.text(.body, weight: .semibold))
                .monospacedDigit()
            Text(detail)
                .font(CharkleTheme.text(.caption))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
    }

    // MARK: - Helpers

    private var cloudDisconnectedTitle: String {
        switch draftAIConfig.provider {
        case .disabled: "未连接云端模型"
        case .chatGPTSubscription:
            syncAndAI.chatGPTSession.status == .reauthRequired ? "ChatGPT 登录已过期" : "ChatGPT 未授权"
        case .gemini: "Gemini 未配置密钥"
        case .openAICompatible: "自定义 API 未配置"
        }
    }

    private var cloudConnectedTitle: String {
        switch draftAIConfig.provider {
        case .disabled: "已关闭"
        case .chatGPTSubscription: "ChatGPT"
        case .gemini: "Google Gemini"
        case .openAICompatible: draftAIConfig.customEndpointFormat.localizedLabel
        }
    }

    private var cloudConnectedSubtitle: String {
        let model = draftAIConfig.chatModel.isEmpty ? "默认模型" : draftAIConfig.chatModel
        switch draftAIConfig.provider {
        case .disabled:
            return "仅本机离线"
        case .chatGPTSubscription:
            let account = syncAndAI.chatGPTSession.email ?? syncAndAI.chatGPTSession.displayName
            return "\(account)（\(model)）"
        case .gemini:
            return model
        case .openAICompatible:
            let host = URL(string: draftAIConfig.baseURL)?.host() ?? draftAIConfig.baseURL
            return "\(host)（\(model)）"
        }
    }

    private func sheetField<F: View>(_ label: String, @ViewBuilder field: () -> F) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(CharkleTheme.text(.caption, weight: .medium))
                .foregroundStyle(.secondary)
            field()
        }
    }

    private func persistAIConfigIfReady(message: String? = nil) {
        guard didLoadDraft else { return }
        let snapshot = draftAIConfig
        guard snapshot != syncAndAI.aiConfig else { return }
        Task {
            await syncAndAI.saveAIConfig(
                snapshot,
                apiKey: nil,
                quiet: message == nil,
                successMessage: message
            )
        }
    }

    private func persistTypeSafeConfigIfReady(message: String? = nil) {
        guard didLoadDraft else { return }
        let snapshot = draftTypeSafeConfig
        guard snapshot != syncAndAI.typeSafeConfig else { return }
        Task {
            await syncAndAI.saveTypeSafeConfig(
                snapshot,
                apiKey: nil,
                quiet: message == nil,
                successMessage: message
            )
        }
    }

    private func applySmartAIDefaults(for provider: CloudAIProviderKind, format: CustomAIEndpointFormat) {
        let knownDefaultURLs: Set<String> = [
            "",
            ChatGPTSignInClient.resource,
            "https://generativelanguage.googleapis.com",
            "https://api.openai.com",
            "https://api.openai.com/v1",
            "https://api.anthropic.com",
            "https://openrouter.ai/api/v1",
            "https://api.deepseek.com/v1",
            "http://localhost:11434/v1"
        ]
        let knownDefaultChats: Set<String> = [
            "",
            "gemini-2.5-flash",
            "gpt-4.1-mini",
            "gpt-5.4-mini",
            "claude-sonnet-4-5",
            "google/gemini-2.5-flash",
            "deepseek-chat",
            "qwen2.5vl:7b"
        ]
        let knownDefaultEmbeddings: Set<String> = [
            "",
            "gemini-embedding-001",
            "text-embedding-3-small",
            "nomic-embed-text"
        ]

        switch provider {
        case .disabled:
            break
        case .chatGPTSubscription:
            draftAIConfig.baseURL = ChatGPTSignInClient.resource
            if knownDefaultChats.contains(draftAIConfig.chatModel) {
                draftAIConfig.chatModel = syncAndAI.chatGPTModels.first?.slug ?? "gpt-5.4-mini"
            }
            draftAIConfig.embeddingModel = ""
        case .gemini:
            if knownDefaultURLs.contains(draftAIConfig.baseURL) {
                draftAIConfig.baseURL = "https://generativelanguage.googleapis.com"
            }
            if knownDefaultChats.contains(draftAIConfig.chatModel) {
                draftAIConfig.chatModel = "gemini-2.5-flash"
            }
            if knownDefaultEmbeddings.contains(draftAIConfig.embeddingModel) {
                draftAIConfig.embeddingModel = "gemini-embedding-001"
            }
        case .openAICompatible:
            if knownDefaultURLs.contains(draftAIConfig.baseURL) {
                draftAIConfig.baseURL = format.defaultBaseURL
            }
            if knownDefaultChats.contains(draftAIConfig.chatModel) {
                draftAIConfig.chatModel = format.defaultChatModel
            }
            if knownDefaultEmbeddings.contains(draftAIConfig.embeddingModel) {
                draftAIConfig.embeddingModel = format.defaultEmbeddingModel
            }
        }
    }
}
