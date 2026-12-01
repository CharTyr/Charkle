import AppKit
import CharkleCanvas
import CharkleCore
import SwiftUI

/// First-launch and re-runnable onboarding studio for Charkle.
/// Preserves every real setup flow (storage, capture/permissions, optional AI, workspace appearance)
/// with serene, visual, prose-free studio controls.
public struct OnboardingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let coordinator: AppCoordinatorStore
    public let syncAndAI: SyncAndAIStore
    public let onToggleNotchPreview: () -> Void
    public let onSyncHotkeysEnabled: (Bool) -> Void
    public let onSyncDefaultNotchTarget: (NotchTargetMode) -> Void
    public let onOpenSettings: (CharkleSettingsTab) -> Void
    public let onFinish: () -> Void

    public enum Step: Int, CaseIterable, Identifiable {
        case welcome = 0
        case storage = 1
        case capture = 2
        case intelligence = 3
        case workspace = 4
        case ready = 5

        public var id: Int { rawValue }

        var shortTitle: String {
            switch self {
            case .welcome: "欢迎"
            case .storage: "存储"
            case .capture: "采集"
            case .intelligence: "AI"
            case .workspace: "外观"
            case .ready: "完成"
            }
        }
    }

    private struct QuickAIPreset: Identifiable {
        let id: String
        let label: String
        let provider: CloudAIProviderKind
        let format: CustomAIEndpointFormat
        let baseURL: String
        let chatModel: String
        let embeddingModel: String
    }

    private static let aiPresets: [QuickAIPreset] = [
        QuickAIPreset(
            id: "gemini",
            label: "Gemini",
            provider: .gemini,
            format: .openAIChatCompletions,
            baseURL: "https://generativelanguage.googleapis.com",
            chatModel: "gemini-2.5-flash",
            embeddingModel: "gemini-embedding-001"
        ),
        QuickAIPreset(
            id: "openai",
            label: "OpenAI",
            provider: .openAICompatible,
            format: .openAIChatCompletions,
            baseURL: "https://api.openai.com/v1",
            chatModel: "gpt-4.1-mini",
            embeddingModel: "text-embedding-3-small"
        ),
        QuickAIPreset(
            id: "claude",
            label: "Claude",
            provider: .openAICompatible,
            format: .anthropicMessages,
            baseURL: "https://api.anthropic.com",
            chatModel: "claude-sonnet-4-5",
            embeddingModel: ""
        ),
        QuickAIPreset(
            id: "deepseek",
            label: "DeepSeek",
            provider: .openAICompatible,
            format: .openAIChatCompletions,
            baseURL: "https://api.deepseek.com/v1",
            chatModel: "deepseek-chat",
            embeddingModel: ""
        ),
        QuickAIPreset(
            id: "ollama",
            label: "Ollama 本地",
            provider: .openAICompatible,
            format: .openAIChatCompletions,
            baseURL: "http://localhost:11434/v1",
            chatModel: "qwen2.5vl:7b",
            embeddingModel: "nomic-embed-text"
        )
    ]

    private let appIconManager = CharkleAppIconManager.shared

    @Namespace private var stepPillNamespace

    @State private var currentStep: Step = .welcome
    @State private var stepDirection: CGFloat = 1
    @State private var skippedSteps: Set<Step> = []
    @State private var heroEntered: Bool = false
    @State private var isSkipButtonHovered: Bool = false

    // Live animated mini-notch preview state on Step 2
    @State private var demoNotchExpanded: Bool = false
    @State private var demoCardDropped: Bool = false
    @State private var demoConfirmed: Bool = false

    // Live macOS Screen Recording permission status
    @State private var hasScreenCapturePermission: Bool = ScreenCapturePermissionChecker.hasScreenRecordingAccess()

    // Real configuration drafts synced immediately on user edits
    @State private var draftSyncConfig: DriveSyncConfig = DriveSyncConfig()
    @State private var webDAVPasswordDraft: String = ""
    @State private var showOAuthSetupSheet: Bool = false

    @State private var draftAIConfig: AIProviderConfig = AIProviderConfig()
    @State private var aiAPIKeyDraft: String = ""
    @State private var localActionHint: String?
    @State private var localActionIsError: Bool = false

    public init(
        coordinator: AppCoordinatorStore,
        syncAndAI: SyncAndAIStore,
        onToggleNotchPreview: @escaping () -> Void,
        onSyncHotkeysEnabled: @escaping (Bool) -> Void,
        onSyncDefaultNotchTarget: @escaping (NotchTargetMode) -> Void = { _ in },
        onOpenSettings: @escaping (CharkleSettingsTab) -> Void = { _ in },
        onFinish: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.syncAndAI = syncAndAI
        self.onToggleNotchPreview = onToggleNotchPreview
        self.onSyncHotkeysEnabled = onSyncHotkeysEnabled
        self.onSyncDefaultNotchTarget = onSyncDefaultNotchTarget
        self.onOpenSettings = onOpenSettings
        self.onFinish = onFinish
    }

    private var sheetBackground: Color {
        SettingsPalette.contentBackground(for: colorScheme)
    }

    private var pedestalBackground: Color {
        SettingsPalette.railBackground(for: colorScheme)
    }

    private var cardBackground: Color {
        SettingsPalette.cardBackground(for: colorScheme)
    }

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: coordinator.accentSource)
    }

    private var selectedStrokeColor: Color {
        CharkleTheme.accentBorder(for: colorScheme, source: coordinator.accentSource)
    }

    private var selectedFillColor: Color {
        CharkleTheme.accentSoft(for: colorScheme, source: coordinator.accentSource)
    }

    public var body: some View {
        let outerShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.dockOuter, style: .continuous)

        ZStack {
            CharkleModalBackdrop()

            GeometryReader { geo in
                let maxAvailableWidth = max(360, geo.size.width - 24)
                let maxAvailableHeight = max(320, geo.size.height - 24)
                let modalWidth = min(max(620, geo.size.width - 72), min(820, maxAvailableWidth))
                let modalHeight = min(max(440, geo.size.height - 64), min(600, maxAvailableHeight))

                VStack(spacing: 0) {
                    headerBar
                        .padding(.horizontal, 22)
                        .padding(.top, 15)
                        .padding(.bottom, 12)

                    CharkleHairlineDivider()

                    ZStack {
                        stepContent(for: currentStep)
                            .id(currentStep)
                            .transition(stepTransition)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                    CharkleHairlineDivider()

                    footerBar
                        .padding(.horizontal, 22)
                        .padding(.vertical, 13)
                }
                .frame(width: modalWidth, height: modalHeight)
                .clipShape(outerShape)
                .background {
                    outerShape
                        .fill(sheetBackground)
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.46 : 0.14), radius: 34, y: 16)
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.05), radius: 8, y: 3)
                }
                .overlay(
                    outerShape.strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                        lineWidth: CharkleTheme.hairlineWidth
                    )
                )
                .scaleEffect(heroEntered ? 1.0 : (reduceMotion ? 1.0 : 0.97))
                .opacity(heroEntered ? 1.0 : 0.0)
                .animation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion), value: heroEntered)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.charkleAccentSource, coordinator.accentSource)
        .tint(activeAccent)
        .ignoresSafeArea(.all)
        .sheet(isPresented: $showOAuthSetupSheet) {
            GoogleOAuthSetupSheet(syncAndAI: syncAndAI, autoSignInAfterSave: true) {
                localActionIsError = false
                localActionHint = "凭据已导入，正在前往登录"
            }
        }
        .onAppear {
            heroEntered = true
        }
        .task(id: coordinator.onboardingRunID) {
            draftSyncConfig = syncAndAI.syncConfig
            draftAIConfig = syncAndAI.aiConfig
            hasScreenCapturePermission = ScreenCapturePermissionChecker.hasScreenRecordingAccess()
            await syncAndAI.loadAll()
            draftSyncConfig = syncAndAI.syncConfig
            draftAIConfig = syncAndAI.aiConfig
        }
        .onChange(of: syncAndAI.syncConfig) { _, latest in
            var merged = latest
            if !draftSyncConfig.webDAVServerURL.isEmpty && latest.webDAVServerURL.isEmpty {
                merged.webDAVServerURL = draftSyncConfig.webDAVServerURL
            }
            if !draftSyncConfig.webDAVUsername.isEmpty && latest.webDAVUsername.isEmpty {
                merged.webDAVUsername = draftSyncConfig.webDAVUsername
            }
            draftSyncConfig = merged
        }
        .onChange(of: syncAndAI.aiConfig) { _, latest in
            draftAIConfig = latest
        }
        .onChange(of: currentStep) { _, next in
            localActionHint = nil
            localActionIsError = false
            if next == .capture {
                hasScreenCapturePermission = ScreenCapturePermissionChecker.hasScreenRecordingAccess()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if currentStep == .capture || currentStep == .ready {
                hasScreenCapturePermission = ScreenCapturePermissionChecker.hasScreenRecordingAccess()
            }
        }
        .onKeyPress(.escape) {
            guard !showOAuthSetupSheet else { return .ignored }
            skipEntireOnboarding()
            return .handled
        }
    }

    private var stepTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let enterOffset = stepDirection * 20
        let exitOffset = -stepDirection * 16
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: enterOffset)),
            removal: .opacity.combined(with: .offset(x: exitOffset))
        )
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                CharkleBrandMark(size: 20)
                Text("Charkle")
                    .font(CharkleTheme.text(.body, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .frame(width: 96, alignment: .leading)

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                ForEach(Step.allCases) { step in
                    let isActive = currentStep == step
                    let isPast = step.rawValue < currentStep.rawValue
                    let wasSkipped = skippedSteps.contains(step)
                    Button {
                        navigate(to: step)
                    } label: {
                        HStack(spacing: 4.5) {
                            if isPast && !wasSkipped {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(SettingsPalette.positiveInk(for: colorScheme))
                            } else {
                                Circle()
                                    .fill(isActive ? activeAccent : Color.primary.opacity(0.20))
                                    .frame(width: 5, height: 5)
                            }
                            Text(step.shortTitle)
                                .font(CharkleTheme.text(.caption, weight: isActive ? .semibold : .medium))
                                .foregroundStyle(isActive ? .primary : .secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background {
                            if isActive {
                                Capsule(style: .continuous)
                                    .fill(cardBackground)
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                                    )
                                    .matchedGeometryEffect(id: "onboarding-step-pill", in: stepPillNamespace)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(SettingsPalette.subtleFill(for: colorScheme), in: Capsule(style: .continuous))
            .animation(CharkleMotion.accessible(CharkleMotion.moveOnScreen, reduced: reduceMotion), value: currentStep)

            Spacer(minLength: 8)

            HStack {
                Spacer()
                if currentStep != .ready {
                    Button {
                        skipEntireOnboarding()
                    } label: {
                        HStack(spacing: 4) {
                            Text("跳过")
                                .font(CharkleTheme.text(.caption, weight: .medium))
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(isSkipButtonHovered ? Color.primary : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            isSkipButtonHovered ? SettingsPalette.subtleFill(for: colorScheme) : Color.clear,
                            in: Capsule(style: .continuous)
                        )
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { isSkipButtonHovered = $0 }
                }
            }
            .frame(width: 96)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            if currentStep != .welcome {
                Button {
                    goPrevious()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("上一步")
                    }
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
            } else {
                Text("随时可跳过")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text("\(currentStep.rawValue + 1) / \(Step.allCases.count)")
                .font(CharkleTheme.text(.caption, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .padding(.trailing, 4)

            switch currentStep {
            case .welcome:
                Button("跳过") {
                    skipEntireOnboarding()
                }
                .buttonStyle(SettingsSecondaryButtonStyle())

                Button {
                    goNext(skipped: false)
                } label: {
                    HStack(spacing: 5) {
                        Text("开始体验")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())

            case .storage, .capture, .intelligence, .workspace:
                Button("跳过") {
                    goNext(skipped: true)
                }
                .buttonStyle(SettingsSecondaryButtonStyle())

                Button {
                    goNext(skipped: false)
                } label: {
                    HStack(spacing: 5) {
                        Text("下一步")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())

            case .ready:
                Button("打开设置") {
                    finishAndOpenSettings(.general)
                }
                .buttonStyle(SettingsSecondaryButtonStyle())

                Button {
                    finishOnboarding()
                } label: {
                    HStack(spacing: 5) {
                        Text("开始体验")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
            }
        }
    }

    // MARK: - Step Router

    @ViewBuilder
    private func stepContent(for step: Step) -> some View {
        switch step {
        case .welcome:
            welcomeStep
        case .storage:
            storageStep
        case .capture:
            captureStep
        case .intelligence:
            intelligenceStep
        case .workspace:
            workspaceStep
        case .ready:
            readyStep
        }
    }

    // MARK: - Step 0: Welcome

    private var welcomeStep: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 10)

            VStack(spacing: 14) {
                CharkleBrandMark(size: 64)
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.12), radius: 12, y: 6)

                VStack(spacing: 5) {
                    Text("欢迎使用 Charkle")
                        .font(CharkleTheme.text(.title, weight: .bold))
                        .tracking(-0.4)
                        .foregroundStyle(.primary)

                    Text("视觉素材库与情绪板工作台")
                        .font(CharkleTheme.text(.body))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                welcomeQuickTile(iconName: "library", title: "存储位置", targetStep: .storage)
                welcomeQuickTile(iconName: "notch", title: "刘海采集", targetStep: .capture)
                welcomeQuickTile(iconName: "ai-spark", title: "AI 智能", targetStep: .intelligence)
                welcomeQuickTile(iconName: "gallery", title: "外观排布", targetStep: .workspace)
            }
            .padding(.horizontal, 48)

            Spacer(minLength: 10)
        }
    }

    private func welcomeQuickTile(iconName: String, title: String, targetStep: Step) -> some View {
        Button {
            navigate(to: targetStep)
        } label: {
            VStack(spacing: 10) {
                CharkleIcon(iconName, style: .layered, size: 36)
                Text(title)
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .background(cardBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                    .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
            )
            .contentShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
        }
        .buttonStyle(CharkleTactileButtonStyle())
    }

    // MARK: - Step 1: Storage

    private var storageStep: some View {
        let activeMode: DriveTransportMode = draftSyncConfig.mode == .gdirectMount ? .directAPIWithGDirect : draftSyncConfig.mode
        let isLocal = activeMode == .localOnly
        let isICloud = activeMode == .iCloudDrive
        let isGoogle = activeMode == .directAPIWithGDirect
        let isWebDAV = activeMode == .webDAV
        let hasGDirect = syncAndAI.gdirectSnapshot.cliPath != nil
        let directAccount: DriveAccountInfo? = {
            guard let acc = syncAndAI.syncStatus.account,
                  acc.source != "WebDAV",
                  acc.source != "本地文件夹" else { return nil }
            return acc
        }()

        let pedestalLabel: String = switch activeMode {
        case .localOnly: "本地存储"
        case .iCloudDrive: "iCloud Drive"
        case .directAPIWithGDirect, .gdirectMount: "Google Drive"
        case .webDAV: "WebDAV"
        }

        return twoColumnStepLayout(
            hero: {
                stepHeroPedestal(
                    iconName: isLocal ? "folder" : "drive",
                    label: pedestalLabel
                )
            },
            content: {
                stepHeading(title: "素材库位置")

                VStack(spacing: 9) {
                    radioChoiceCard(
                        title: "本地文件夹",
                        badge: nil,
                        badgeTint: SettingsPalette.positiveInk(for: colorScheme),
                        iconName: "library",
                        isSelected: isLocal
                    ) {
                        selectStorageMode(.localOnly)
                    } detail: {
                        HStack(spacing: 8) {
                            Text(draftSyncConfig.localLibraryPath.isEmpty ? "~/Pictures/Charkle" : draftSyncConfig.localLibraryPath)
                                .font(CharkleTheme.text(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("选择目录…") {
                                pickLocalFolder()
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                        }
                    }

                    radioChoiceCardCustomIcon(
                        title: "iCloud Drive",
                        badge: nil,
                        badgeTint: SettingsPalette.positiveInk(for: colorScheme),
                        isSelected: isICloud,
                        icon: {
                            Image(systemName: "icloud")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(isICloud ? .primary : .secondary)
                        }
                    ) {
                        selectStorageMode(.iCloudDrive)
                    } detail: {
                        HStack(spacing: 8) {
                            Text("目录")
                                .font(CharkleTheme.text(.caption))
                                .foregroundStyle(.secondary)
                            TextField("Charkle", text: $draftSyncConfig.iCloudFolderName)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .onSubmit {
                                    selectStorageMode(.iCloudDrive)
                                }
                        }
                    }

                    radioChoiceCard(
                        title: "Google Drive",
                        badge: directAccount != nil ? "已连接" : nil,
                        badgeTint: SettingsPalette.positiveInk(for: colorScheme),
                        iconName: "drive-sync",
                        isSelected: isGoogle
                    ) {
                        selectStorageMode(.directAPIWithGDirect)
                    } detail: {
                        HStack(spacing: 8) {
                            if let account = directAccount {
                                SettingsStatusBadge(account.email, tint: SettingsPalette.positiveInk(for: colorScheme))
                                Spacer()
                            } else if syncAndAI.hasGoogleOAuthClient {
                                Spacer()
                                Button {
                                    Task {
                                        let ok = await syncAndAI.signInGoogleDrive()
                                        localActionIsError = !ok
                                        localActionHint = ok
                                            ? "已连接 Google Drive"
                                            : (syncAndAI.errorMessage ?? "登录未完成")
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        if syncAndAI.isBusy { ProgressView().controlSize(.mini) }
                                        Text("登录账号")
                                    }
                                }
                                .buttonStyle(SettingsPrimaryButtonStyle())
                                .fixedSize()
                                .disabled(syncAndAI.isBusy)
                            } else {
                                Spacer()
                                if hasGDirect {
                                    Button("导入并登录") {
                                        Task {
                                            if await syncAndAI.importGoogleOAuthFromGDirect() {
                                                let ok = await syncAndAI.signInGoogleDrive()
                                                localActionIsError = !ok
                                                localActionHint = ok ? "已连接 Google Drive" : (syncAndAI.errorMessage ?? "登录未完成")
                                            }
                                        }
                                    }
                                    .buttonStyle(SettingsPrimaryButtonStyle())
                                    .fixedSize()
                                    .disabled(syncAndAI.isBusy)

                                    Button("配置凭据…") {
                                        showOAuthSetupSheet = true
                                    }
                                    .buttonStyle(SettingsSecondaryButtonStyle())
                                    .fixedSize()
                                } else {
                                    Button("配置凭据…") {
                                        showOAuthSetupSheet = true
                                    }
                                    .buttonStyle(SettingsPrimaryButtonStyle())
                                    .fixedSize()
                                }
                            }
                        }
                    }

                    radioChoiceCard(
                        title: "WebDAV",
                        badge: (isWebDAV && !draftSyncConfig.webDAVServerURL.isEmpty && syncAndAI.hasWebDAVPassword) ? "已保存" : nil,
                        badgeTint: SettingsPalette.positiveInk(for: colorScheme),
                        iconName: "drive-sync",
                        isSelected: isWebDAV
                    ) {
                        selectStorageMode(.webDAV)
                    } detail: {
                        VStack(spacing: 8) {
                            TextField("服务器地址", text: $draftSyncConfig.webDAVServerURL)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                            HStack(spacing: 8) {
                                TextField("用户名", text: $draftSyncConfig.webDAVUsername)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                SecureField(syncAndAI.hasWebDAVPassword ? "留空保持密码" : "应用密码", text: $webDAVPasswordDraft)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                Button("测试并保存") {
                                    Task {
                                        let ok = await syncAndAI.testWebDAVConnection(
                                            config: draftSyncConfig,
                                            password: webDAVPasswordDraft.isEmpty ? nil : webDAVPasswordDraft
                                        )
                                        localActionIsError = !ok
                                        localActionHint = ok
                                            ? "WebDAV 已保存"
                                            : (syncAndAI.errorMessage ?? "连接失败")
                                    }
                                }
                                .buttonStyle(SettingsPrimaryButtonStyle())
                                .fixedSize()
                                .disabled(syncAndAI.isBusy || draftSyncConfig.webDAVServerURL.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                    }
                }

                SettingsRow(title: "拖入本地文件时") {
                    LocalImportModePicker(coordinator: coordinator)
                        .accessibilityLabel("拖入本地文件时")
                }
                .background(cardBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                        .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                )

                inlineFeedbackPill
            }
        )
    }

    // MARK: - Step 2: Capture & Shortcuts

    private var captureStep: some View {
        let captureKey = GlobalHotkeyManager.displayString(for: .captureArea, fallback: "⌥⇧A")
        let clipboardKey = GlobalHotkeyManager.displayString(for: .collectClipboard, fallback: "⌥⇧V")
        let notchKey = GlobalHotkeyManager.displayString(for: .toggleNotchShelf, fallback: "⌥⇧S")

        return twoColumnStepLayout(
            hero: {
                VStack(spacing: 14) {
                    Spacer(minLength: 4)
                    miniNotchAnimatedDemo

                    Button {
                        onToggleNotchPreview()
                    } label: {
                        HStack(spacing: 6) {
                            CharkleIcon("notch", style: .duotone, size: 15)
                            Text("预览刘海 (\(notchKey))")
                                .font(CharkleTheme.text(.caption, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .disabled(!coordinator.notchShelfEnabled)
                    Spacer(minLength: 4)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(pedestalBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                        .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                )
            },
            content: {
                stepHeading(title: "采集与快捷键")

                // Live macOS Screen Recording Permission
                HStack(alignment: .center, spacing: 12) {
                    HStack(spacing: 7) {
                        Text("屏幕录制权限")
                            .font(CharkleTheme.text(.body, weight: .medium))
                            .foregroundStyle(.primary)
                        SettingsStatusBadge(
                            hasScreenCapturePermission ? "已授权" : "未授权",
                            tint: hasScreenCapturePermission
                                ? SettingsPalette.positiveInk(for: colorScheme)
                                : SettingsPalette.warningInk(for: colorScheme)
                        )
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        Button("重新检测") {
                            hasScreenCapturePermission = ScreenCapturePermissionChecker.hasScreenRecordingAccess()
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()

                        if !hasScreenCapturePermission {
                            Button("打开系统设置") {
                                _ = ScreenCapturePermissionChecker.requestAccessPromptIfNeeded()
                                ScreenCapturePermissionChecker.openSystemSettings()
                            }
                            .buttonStyle(SettingsPrimaryButtonStyle())
                            .fixedSize()
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(cardBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                        .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                )

                // Notch Shelf & Hotkeys
                VStack(spacing: 0) {
                    instantSwitchRow(
                        title: "启用刘海浮窗",
                        subtitle: nil,
                        isOn: Binding(
                            get: { coordinator.notchShelfEnabled },
                            set: { coordinator.notchShelfEnabled = $0 }
                        )
                    )
                    SettingsCardDivider()
                    instantSwitchRow(
                        title: "悬停顶部自动展开",
                        subtitle: nil,
                        isOn: Binding(
                            get: { coordinator.notchHoverTriggerEnabled },
                            set: { coordinator.notchHoverTriggerEnabled = $0 }
                        ),
                        disabled: !coordinator.notchShelfEnabled
                    )
                    SettingsCardDivider()
                    HStack(spacing: 12) {
                        Text("默认收纳目标")
                            .font(CharkleTheme.text(.body, weight: .medium))
                            .foregroundStyle(coordinator.notchShelfEnabled ? .primary : .secondary)
                        Spacer(minLength: 8)
                        Picker("", selection: Binding(
                            get: { coordinator.defaultNotchTargetMode },
                            set: { newMode in
                                coordinator.defaultNotchTargetMode = newMode
                                onSyncDefaultNotchTarget(newMode)
                            }
                        )) {
                            ForEach(NotchTargetMode.allCases, id: \.self) { mode in
                                Text(mode.localizedTitle).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 146)
                        .disabled(!coordinator.notchShelfEnabled)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .opacity(coordinator.notchShelfEnabled ? 1.0 : 0.55)

                    SettingsCardDivider()
                    instantSwitchRow(
                        title: "全局快捷键",
                        subtitle: "\(captureKey) / \(clipboardKey) / \(notchKey)",
                        isOn: Binding(
                            get: { coordinator.globalHotkeysEnabled },
                            set: { newVal in
                                coordinator.globalHotkeysEnabled = newVal
                                onSyncHotkeysEnabled(newVal)
                            }
                        )
                    )
                }
                .background(cardBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                        .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                )
            }
        )
        .task(id: currentStep == .capture) {
            guard currentStep == .capture else { return }
            if reduceMotion {
                demoNotchExpanded = true
                demoCardDropped = false
                demoConfirmed = true
                return
            }
            while !Task.isCancelled && currentStep == .capture {
                demoNotchExpanded = false
                demoCardDropped = false
                demoConfirmed = false
                try? await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled else { break }
                withAnimation(CharkleMotion.notchMorphSpring) {
                    demoNotchExpanded = true
                }
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { break }
                withAnimation(CharkleMotion.enterMd) {
                    demoCardDropped = true
                }
                try? await Task.sleep(for: .milliseconds(520))
                guard !Task.isCancelled else { break }
                withAnimation(CharkleMotion.settleStrong) {
                    demoConfirmed = true
                }
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    private var miniNotchAnimatedDemo: some View {
        let targetText = coordinator.defaultNotchTargetMode.localizedTitle
        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color(charkleHex: "#242730"), Color(charkleHex: "#181A20")]
                            : [Color(charkleHex: "#E7EAEF"), Color(charkleHex: "#F3F4F6")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                        .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                )

            VStack(spacing: 6) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.20))
                    .frame(width: 26, height: 3.5)
                    .padding(.top, 5)

                if demoNotchExpanded {
                    HStack(spacing: 6) {
                        Image(systemName: demoConfirmed ? "checkmark.circle.fill" : "arrow.down.doc.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(demoConfirmed ? Color(charkleHex: "#4ADE80") : Color(charkleHex: "#60A5FA"))
                        Text(demoConfirmed ? "已收入\(targetText)" : "松手即存")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        (demoConfirmed ? Color(charkleHex: "#3D9970") : Color(charkleHex: "#3B82F6")).opacity(0.22),
                        in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                }
            }
            .frame(width: demoNotchExpanded ? 162 : 64, height: demoNotchExpanded ? 64 : 16, alignment: .top)
            .background(
                Color.black,
                in: UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: demoNotchExpanded ? CharkleTheme.Radius.cardOuter : CharkleTheme.Radius.sm,
                    bottomTrailingRadius: demoNotchExpanded ? CharkleTheme.Radius.cardOuter : CharkleTheme.Radius.sm,
                    topTrailingRadius: 0,
                    style: .continuous
                )
            )
            .shadow(color: Color.black.opacity(0.26), radius: 8, y: 4)

            RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(charkleHex: "#3B74E8"), Color(charkleHex: "#2A8F9D")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 34, height: 24)
                .overlay(
                    Image(systemName: "photo")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                )
                .shadow(color: Color.black.opacity(0.18), radius: 6, y: 3)
                .offset(y: demoCardDropped ? 28 : 96)
                .scaleEffect(demoConfirmed ? 0.65 : (demoCardDropped ? 0.92 : 1.0))
                .opacity(demoConfirmed ? 0.0 : 1.0)
        }
        .frame(height: 152)
        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous))
    }

    // MARK: - Step 3: Intelligence

    private var intelligenceStep: some View {
        let isLocalOnly = draftAIConfig.provider == .disabled
        let isChatGPT = draftAIConfig.provider == .chatGPTSubscription
        let isAPI = draftAIConfig.provider == .gemini || draftAIConfig.provider == .openAICompatible
        let isLocalOllama = draftAIConfig.provider == .openAICompatible &&
            (draftAIConfig.baseURL.lowercased().contains("localhost") || draftAIConfig.baseURL.contains("127.0.0.1"))

        let pedestalLabel: String = switch draftAIConfig.provider {
        case .disabled: "本机离线"
        case .chatGPTSubscription: "ChatGPT"
        case .gemini: "Gemini"
        case .openAICompatible: "自定义 API"
        }

        return twoColumnStepLayout(
            hero: {
                stepHeroPedestal(
                    iconName: "ai-spark",
                    label: pedestalLabel
                )
            },
            content: {
                stepHeading(title: "AI 智能")

                VStack(spacing: 9) {
                    radioChoiceCard(
                        title: "仅本机离线",
                        badge: nil,
                        badgeTint: SettingsPalette.positiveInk(for: colorScheme),
                        iconName: "similar",
                        isSelected: isLocalOnly
                    ) {
                        selectAIProvider(.disabled)
                    } detail: {
                        EmptyView()
                    }

                    radioChoiceCardCustomIcon(
                        title: "ChatGPT 订阅",
                        badge: syncAndAI.chatGPTSession.status == .connected ? "已连接" : nil,
                        badgeTint: SettingsPalette.positiveInk(for: colorScheme),
                        isSelected: isChatGPT,
                        icon: {
                            SettingsHelpers.chatGPTBrandMark(size: 17, color: isChatGPT ? .primary : .secondary)
                        }
                    ) {
                        selectAIProvider(.chatGPTSubscription)
                    } detail: {
                        HStack(spacing: 10) {
                            if syncAndAI.chatGPTSession.status == .connected {
                                SettingsStatusBadge(
                                    syncAndAI.chatGPTSession.displayName,
                                    tint: SettingsPalette.positiveInk(for: colorScheme)
                                )
                                Spacer()
                            } else {
                                Spacer()
                                Button {
                                    Task {
                                        let ok = await syncAndAI.signInWithChatGPT()
                                        localActionIsError = !ok
                                        localActionHint = ok
                                            ? "已连接 ChatGPT"
                                            : (syncAndAI.errorMessage ?? "连接未完成")
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        if syncAndAI.isSigningInChatGPT { ProgressView().controlSize(.mini) }
                                        Text("登录 ChatGPT")
                                    }
                                }
                                .buttonStyle(SettingsPrimaryButtonStyle())
                                .fixedSize()
                                .disabled(syncAndAI.isSigningInChatGPT)
                            }
                        }
                    }

                    radioChoiceCard(
                        title: "Gemini / 自定义 API",
                        badge: (isAPI && (syncAndAI.hasStoredAIKey || isLocalOllama)) ? "已配置" : nil,
                        badgeTint: SettingsPalette.positiveInk(for: colorScheme),
                        iconName: "sparkle-board",
                        isSelected: isAPI
                    ) {
                        if !isAPI {
                            applyAIPreset(Self.aiPresets[0])
                        }
                    } detail: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                ForEach(Self.aiPresets) { preset in
                                    let active = isPresetActive(preset)
                                    Button(preset.label) {
                                        applyAIPreset(preset)
                                    }
                                    .font(CharkleTheme.text(.caption, weight: active ? .semibold : .medium))
                                    .foregroundStyle(
                                        active
                                            ? CharkleTheme.accentButtonForeground(for: colorScheme, source: coordinator.accentSource)
                                            : Color.primary.opacity(0.82)
                                    )
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        active
                                            ? CharkleTheme.accentButtonFill(for: colorScheme, source: coordinator.accentSource)
                                            : SettingsPalette.subtleFill(for: colorScheme),
                                        in: Capsule(style: .continuous)
                                    )
                                    .buttonStyle(.plain)
                                }
                            }

                            HStack(spacing: 8) {
                                TextField("模型名称", text: $draftAIConfig.chatModel)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)

                                if draftAIConfig.provider == .openAICompatible {
                                    TextField("服务地址", text: $draftAIConfig.baseURL)
                                        .textFieldStyle(.roundedBorder)
                                        .controlSize(.small)
                                }
                            }

                            HStack(spacing: 8) {
                                SecureField(
                                    isLocalOllama
                                        ? "本地 Ollama 可留空"
                                        : (syncAndAI.hasStoredAIKey ? "留空保持密钥" : "API Key"),
                                    text: $aiAPIKeyDraft
                                )
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)

                                Button("保存") {
                                    Task {
                                        let trimmedKey = aiAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                        await syncAndAI.saveAIConfig(draftAIConfig, apiKey: trimmedKey.isEmpty ? nil : trimmedKey, quiet: false)
                                        aiAPIKeyDraft = ""
                                        localActionIsError = syncAndAI.errorMessage != nil
                                        localActionHint = syncAndAI.errorMessage ?? "已保存"
                                    }
                                }
                                .buttonStyle(SettingsPrimaryButtonStyle())
                                .fixedSize()
                            }
                        }
                    }
                }

                inlineFeedbackPill
            }
        )
    }

    // MARK: - Step 4: Workspace Appearance

    private var workspaceStep: some View {
        let accentFill = CharkleTheme.accentButtonFill(for: colorScheme, source: coordinator.accentSource)
        let accentInk = CharkleTheme.accentButtonForeground(for: colorScheme, source: coordinator.accentSource)

        return twoColumnStepLayout(
            hero: {
                VStack(spacing: 14) {
                    Spacer(minLength: 4)
                    CharkleIcon("gallery", style: .layered, size: 54)

                    galleryLayoutMiniPreview(mode: coordinator.galleryLayoutMode)
                        .padding(12)
                        .background(cardBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                                .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                        )
                        .animation(CharkleMotion.accessible(CharkleMotion.moveOnScreen, reduced: reduceMotion), value: coordinator.galleryLayoutMode)
                    Spacer(minLength: 4)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(pedestalBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                        .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                )
            },
            content: {
                stepHeading(title: "外观与排布")

                VStack(alignment: .leading, spacing: 7) {
                    Text("应用图标")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(SettingsPalette.sectionLabel(for: colorScheme))

                    HStack(spacing: 10) {
                        ForEach(CharkleAppIconVariant.allCases) { variant in
                            let selected = appIconManager.currentVariant == variant
                            Button {
                                withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                                    appIconManager.select(variant)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack(alignment: .topTrailing) {
                                        if let img = appIconManager.previewImage(for: variant) {
                                            Image(nsImage: img)
                                                .resizable()
                                                .interpolation(.high)
                                                .aspectRatio(contentMode: .fit)
                                                .frame(width: 44, height: 44)
                                                .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous))
                                                .shadow(color: Color.black.opacity(0.15), radius: 5, y: 2)
                                        }
                                        if selected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(accentInk, accentFill)
                                                .offset(x: 4, y: -4)
                                        }
                                    }
                                    Text(variant.title)
                                        .font(CharkleTheme.text(.body, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                }
                                .padding(11)
                                .background(
                                    selected ? selectedFillColor : cardBackground,
                                    in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                                        .strokeBorder(
                                            selected ? selectedStrokeColor : SettingsPalette.border(for: colorScheme),
                                            lineWidth: selected ? 1.5 : CharkleTheme.hairlineWidth
                                        )
                                )
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("默认画廊排布")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(SettingsPalette.sectionLabel(for: colorScheme))

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 8),
                            GridItem(.flexible(), spacing: 8),
                            GridItem(.flexible(), spacing: 8)
                        ],
                        spacing: 8
                    ) {
                        galleryModeCard(mode: .verticalMasonry, title: "纵向瀑布流", iconName: "masonry-vertical")
                        galleryModeCard(mode: .horizontalJustified, title: "横向等高", iconName: "masonry-horizontal")
                        galleryModeCard(mode: .galleryFilmstrip, title: "画廊视图", iconName: "quicklook")
                        galleryModeCard(mode: .ringGallery, title: "3D 环幕", iconName: "gallery-ring")
                        galleryModeCard(mode: .compactList, title: "紧凑视图", iconName: "compact-list")
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启动时收起侧边栏")
                            .font(CharkleTheme.text(.body, weight: .medium))
                        Text("⌘\\")
                            .font(CharkleTheme.text(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { coordinator.isSidebarCollapsed },
                        set: { coordinator.isSidebarCollapsed = $0 }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(cardBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                        .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                )
            }
        )
    }

    private func galleryModeCard(
        mode: GalleryLayoutMode,
        title: String,
        iconName: String
    ) -> some View {
        let selected = coordinator.defaultGalleryLayoutMode == mode
        return Button {
            withAnimation(CharkleMotion.accessible(CharkleMotion.moveOnScreen, reduced: reduceMotion)) {
                coordinator.setDefaultGalleryLayoutMode(mode)
            }
        } label: {
            HStack(spacing: 8) {
                CharkleIcon(iconName, style: .duotone, size: 16, isActive: selected)
                Text(title)
                    .font(CharkleTheme.text(.caption, weight: selected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                radioIndicator(isSelected: selected)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? selectedFillColor : cardBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                    .strokeBorder(
                        selected ? selectedStrokeColor : SettingsPalette.border(for: colorScheme),
                        lineWidth: selected ? 1.5 : CharkleTheme.hairlineWidth
                    )
            )
        }
        .buttonStyle(CharkleTactileButtonStyle())
    }

    private func galleryLayoutMiniPreview(mode: GalleryLayoutMode) -> some View {
        let accent = activeAccent
        let tile = Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09)
        return VStack(alignment: .leading, spacing: 7) {
            Text(mode.localizedLabel)
                .font(CharkleTheme.text(.caption, weight: .semibold))
                .foregroundStyle(.secondary)

            Group {
                switch mode {
                case .verticalMasonry:
                    HStack(alignment: .top, spacing: 6) {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(accent.opacity(0.45)).frame(height: 46)
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(tile).frame(height: 30)
                        }
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(tile).frame(height: 28)
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(tile).frame(height: 48)
                        }
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(tile).frame(height: 38)
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(accent.opacity(0.28)).frame(height: 38)
                        }
                    }
                case .horizontalJustified:
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(accent.opacity(0.45)).frame(width: 68, height: 37)
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(tile).frame(maxWidth: .infinity, minHeight: 37, maxHeight: 37)
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(tile).frame(width: 38, height: 37)
                        }
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(tile).frame(width: 44, height: 37)
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(accent.opacity(0.28)).frame(maxWidth: .infinity, minHeight: 37, maxHeight: 37)
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous).fill(tile).frame(width: 56, height: 37)
                        }
                    }
                case .galleryFilmstrip:
                    VStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                            .fill(accent.opacity(0.42))
                            .frame(height: 58)
                        HStack(spacing: 5) {
                            ForEach(0..<5, id: \.self) { i in
                                RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                                    .fill(i == 2 ? accent : tile)
                                    .frame(height: 16)
                            }
                        }
                    }
                case .ringGallery:
                    HStack(alignment: .center, spacing: 6) {
                        RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                            .fill(tile.opacity(0.65))
                            .frame(width: 26, height: 50)
                        RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                            .fill(tile)
                            .frame(width: 34, height: 64)
                        RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                            .fill(accent.opacity(0.45))
                            .frame(width: 44, height: 78)
                        RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                            .fill(tile)
                            .frame(width: 34, height: 64)
                        RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                            .fill(tile.opacity(0.65))
                            .frame(width: 26, height: 50)
                    }
                    .frame(maxWidth: .infinity)
                case .compactList:
                    VStack(spacing: 6) {
                        ForEach(0..<2, id: \.self) { row in
                            HStack(spacing: 6) {
                                ForEach(0..<2, id: \.self) { col in
                                    HStack(spacing: 6) {
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .fill(row == 0 && col == 0 ? accent.opacity(0.45) : tile)
                                            .frame(width: 18, height: 24)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Capsule().fill(tile).frame(height: 5)
                                            Capsule().fill(tile.opacity(0.65)).frame(width: 36, height: 4)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(6)
                                    .background(tile.opacity(0.32), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous))
                                }
                            }
                        }
                    }
                }
            }
            .frame(height: 82)
        }
    }

    // MARK: - Step 5: Ready

    private var readyStep: some View {
        let storageSummary: String = switch draftSyncConfig.mode {
        case .localOnly: "本地文件夹"
        case .iCloudDrive: "iCloud Drive"
        case .directAPIWithGDirect, .gdirectMount:
            syncAndAI.syncStatus.account?.email ?? "Google Drive"
        case .webDAV:
            draftSyncConfig.webDAVServerURL.isEmpty ? "WebDAV" : "WebDAV"
        }

        let captureSummary: String = {
            let notchPart = coordinator.notchShelfEnabled
                ? "刘海 → \(coordinator.defaultNotchTargetMode.localizedTitle)"
                : "刘海关闭"
            let permPart = hasScreenCapturePermission ? "录屏已授权" : "录屏未授权"
            return "\(notchPart) / \(permPart)"
        }()

        let aiSummary: String = switch draftAIConfig.provider {
        case .disabled: "本机离线"
        case .chatGPTSubscription:
            syncAndAI.chatGPTSession.status == .connected ? "ChatGPT" : "ChatGPT（未登录）"
        case .gemini:
            syncAndAI.hasStoredAIKey ? "Gemini" : "Gemini（未填密钥）"
        case .openAICompatible:
            draftAIConfig.chatModel.isEmpty ? "自定义 API" : draftAIConfig.chatModel
        }

        let workspaceSummary = "\(appIconManager.currentVariant.title) / \(coordinator.galleryLayoutMode.localizedLabel)"

        return VStack(spacing: 22) {
            Spacer(minLength: 6)

            VStack(spacing: 12) {
                CharkleIcon("ready", style: .layered, size: 58)
                Text("准备就绪")
                    .font(CharkleTheme.text(.title, weight: .bold))
                    .tracking(-0.35)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                readySummaryCard(
                    icon: "library",
                    title: "存储",
                    value: storageSummary,
                    skipped: skippedSteps.contains(.storage),
                    targetStep: .storage
                )
                readySummaryCard(
                    icon: "notch",
                    title: "采集",
                    value: captureSummary,
                    skipped: skippedSteps.contains(.capture),
                    targetStep: .capture
                )
                readySummaryCard(
                    icon: "ai-spark",
                    title: "AI",
                    value: aiSummary,
                    skipped: skippedSteps.contains(.intelligence),
                    targetStep: .intelligence
                )
                readySummaryCard(
                    icon: "gallery",
                    title: "外观",
                    value: workspaceSummary,
                    skipped: skippedSteps.contains(.workspace),
                    targetStep: .workspace
                )
            }
            .padding(.horizontal, 44)

            Spacer(minLength: 6)
        }
    }

    private func readySummaryCard(
        icon: String,
        title: String,
        value: String,
        skipped: Bool,
        targetStep: Step
    ) -> some View {
        Button {
            navigate(to: targetStep)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                        .fill(SettingsPalette.subtleFill(for: colorScheme))
                        .frame(width: 34, height: 34)
                    CharkleIcon(icon, style: .duotone, size: 18, isActive: !skipped)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(value)
                        .font(CharkleTheme.text(.body, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(cardBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                    .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
            )
        }
        .buttonStyle(CharkleTactileButtonStyle())
    }

    // MARK: - Reusable Layout Primitives

    private func twoColumnStepLayout<Hero: View, Content: View>(
        @ViewBuilder hero: () -> Hero,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 20) {
            hero()
                .frame(width: 218)
                .frame(maxHeight: .infinity)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    content()
                }
                .padding(.vertical, 2)
                .padding(.trailing, 2)
                .charkleCleanScrollbars(hidden: true)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(22)
    }

    private func stepHeroPedestal(iconName: String, label: String) -> some View {
        VStack(spacing: 14) {
            Spacer(minLength: 6)
            CharkleIcon(iconName, style: .layered, size: 62)
                .id(iconName)
                .transition(CharkleMotion.originTransition(anchor: .center, scale: 0.92, reduced: reduceMotion))
                .animation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion), value: iconName)

            Text(label)
                .font(CharkleTheme.text(.body, weight: .semibold))
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(pedestalBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                .strokeBorder(SettingsPalette.border(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
        )
    }

    private func stepHeading(title: String) -> some View {
        Text(title)
            .font(CharkleTheme.text(.title, weight: .bold))
            .tracking(-0.3)
    }

    private func radioChoiceCard<Detail: View>(
        title: String,
        badge: String?,
        badgeTint: Color,
        iconName: String,
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        radioChoiceCardCustomIcon(
            title: title,
            badge: badge,
            badgeTint: badgeTint,
            isSelected: isSelected,
            icon: {
                CharkleIcon(iconName, style: .duotone, size: 17, color: isSelected ? .primary : .secondary, isActive: isSelected)
            },
            action: action,
            detail: detail
        )
    }

    private func radioChoiceCardCustomIcon<Icon: View, Detail: View>(
        title: String,
        badge: String?,
        badgeTint: Color,
        isSelected: Bool,
        @ViewBuilder icon: () -> Icon,
        action: @escaping () -> Void,
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: action) {
                HStack(alignment: .center, spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                            .fill(SettingsPalette.subtleFill(for: colorScheme))
                            .frame(width: 32, height: 32)
                        icon()
                    }

                    HStack(spacing: 6) {
                        Text(title)
                            .font(CharkleTheme.text(.body, weight: .semibold))
                            .foregroundStyle(.primary)
                        if let badge {
                            SettingsStatusBadge(badge, tint: badgeTint)
                        }
                    }

                    Spacer(minLength: 6)
                    radioIndicator(isSelected: isSelected)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isSelected {
                detail()
                    .padding(.leading, 43)
                    .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : -4)))
            }
        }
        .padding(12)
        .background(isSelected ? selectedFillColor : cardBackground, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
                .strokeBorder(
                    isSelected ? selectedStrokeColor : SettingsPalette.border(for: colorScheme),
                    lineWidth: isSelected ? 1.5 : CharkleTheme.hairlineWidth
                )
        )
        .animation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion), value: isSelected)
    }

    private func radioIndicator(isSelected: Bool) -> some View {
        ZStack {
            Circle()
                .strokeBorder(
                    isSelected ? activeAccent : Color.primary.opacity(0.24),
                    lineWidth: isSelected ? 2 : 1.25
                )
                .frame(width: 16, height: 16)
            if isSelected {
                Circle()
                    .fill(activeAccent)
                    .frame(width: 7, height: 7)
                    .transition(CharkleMotion.originTransition(anchor: .center, scale: 0.86, reduced: reduceMotion))
            }
        }
    }

    private func instantSwitchRow(
        title: String,
        subtitle: String?,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(disabled ? .secondary : .primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(CharkleTheme.text(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(disabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10.5)
        .opacity(disabled ? 0.55 : 1.0)
    }

    @ViewBuilder
    private var inlineFeedbackPill: some View {
        if let hint = localActionHint {
            let tint = localActionIsError
                ? SettingsPalette.warningInk(for: colorScheme)
                : SettingsPalette.positiveInk(for: colorScheme)
            HStack(spacing: 7) {
                Image(systemName: localActionIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(tint)
                Text(hint)
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(tint.opacity(colorScheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                    .strokeBorder(tint.opacity(0.22), lineWidth: CharkleTheme.hairlineWidth)
            )
            .transition(CharkleMotion.originTransition(anchor: .top, scale: 0.97, reduced: reduceMotion))
        }
    }

    // MARK: - Actions & Persistence

    private func navigate(to step: Step) {
        guard step != currentStep else { return }
        stepDirection = step.rawValue > currentStep.rawValue ? 1 : -1
        withAnimation(CharkleMotion.accessible(CharkleMotion.onboardingStepSlide, reduced: reduceMotion)) {
            currentStep = step
        }
    }

    private func goNext(skipped: Bool) {
        if skipped {
            skippedSteps.insert(currentStep)
        } else {
            skippedSteps.remove(currentStep)
        }
        guard let next = Step(rawValue: currentStep.rawValue + 1) else {
            finishOnboarding()
            return
        }
        navigate(to: next)
    }

    private func goPrevious() {
        guard let prev = Step(rawValue: currentStep.rawValue - 1) else { return }
        navigate(to: prev)
    }

    private func skipEntireOnboarding() {
        coordinator.showToast("已跳过引导", icon: "forward.end.fill")
        onFinish()
    }

    private func finishOnboarding() {
        onFinish()
    }

    private func finishAndOpenSettings(_ tab: CharkleSettingsTab) {
        onFinish()
        onOpenSettings(tab)
    }

    private func selectStorageMode(_ mode: DriveTransportMode) {
        skippedSteps.remove(.storage)
        draftSyncConfig.mode = mode
        if mode == .iCloudDrive {
            draftSyncConfig.backends = [
                SyncBackendProfile(
                    id: SyncBackendProfile.legacyPrimaryID,
                    name: "iCloud Drive",
                    mode: .iCloudDrive,
                    isEnabled: true,
                    isPrimary: true,
                    iCloudFolderName: draftSyncConfig.iCloudFolderName
                )
            ]
            draftSyncConfig.synchronizePrimaryFields()
        } else if !draftSyncConfig.backends.isEmpty {
            draftSyncConfig.backends = []
        }
        Task {
            await syncAndAI.saveSyncConfig(draftSyncConfig, quiet: true)
        }
    }

    private func pickLocalFolder() {
        if let picked = SettingsHelpers.pickLocalDirectory(initialPath: draftSyncConfig.localLibraryPath) {
            skippedSteps.remove(.storage)
            draftSyncConfig.mode = .localOnly
            draftSyncConfig.localLibraryPath = picked
            if !draftSyncConfig.backends.isEmpty {
                draftSyncConfig.backends = []
            }
            Task {
                await syncAndAI.saveSyncConfig(draftSyncConfig, quiet: true)
                localActionIsError = false
                localActionHint = "已选择：\((picked as NSString).lastPathComponent)"
            }
        }
    }

    private func selectAIProvider(_ provider: CloudAIProviderKind) {
        skippedSteps.remove(.intelligence)
        draftAIConfig.provider = provider
        if provider == .gemini && draftAIConfig.chatModel.isEmpty {
            draftAIConfig.chatModel = "gemini-2.5-flash"
            draftAIConfig.baseURL = "https://generativelanguage.googleapis.com"
        }
        Task {
            await syncAndAI.saveAIConfig(draftAIConfig, apiKey: nil, quiet: true)
            await syncAndAI.refreshAIKeyPresence(for: provider)
        }
    }

    private func applyAIPreset(_ preset: QuickAIPreset) {
        skippedSteps.remove(.intelligence)
        draftAIConfig.provider = preset.provider
        draftAIConfig.customEndpointFormat = preset.format
        draftAIConfig.baseURL = preset.baseURL
        draftAIConfig.chatModel = preset.chatModel
        draftAIConfig.embeddingModel = preset.embeddingModel
        Task {
            await syncAndAI.saveAIConfig(draftAIConfig, apiKey: nil, quiet: true)
            await syncAndAI.refreshAIKeyPresence(for: preset.provider)
        }
    }

    private func isPresetActive(_ preset: QuickAIPreset) -> Bool {
        if preset.provider == .gemini {
            return draftAIConfig.provider == .gemini
        }
        return draftAIConfig.provider == .openAICompatible &&
            draftAIConfig.baseURL.lowercased().contains(
                URL(string: preset.baseURL)?.host?.lowercased() ?? preset.baseURL.lowercased()
            )
    }
}
