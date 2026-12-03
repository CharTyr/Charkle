import AppKit
import CharkleCanvas
import CharkleCore
import SwiftUI

/// First-launch and re-runnable two-screen onboarding studio for Charkle:
/// 1. Storage (welcome header, library location, and local file import mode)
/// 2. Notch Shelf introduction (looping demo illustration, live preview, enable switch)
public struct OnboardingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let coordinator: AppCoordinatorStore
    public let syncAndAI: SyncAndAIStore
    public let onToggleNotchPreview: () -> Void
    public let onFinish: () -> Void

    public enum Step: Int, CaseIterable, Identifiable {
        case storage = 0
        case notchShelf = 1

        public var id: Int { rawValue }

        var shortTitle: String {
            switch self {
            case .storage: "存储"
            case .notchShelf: "刘海托盘"
            }
        }
    }

    private enum NotchDemoPhase: Equatable {
        case idle
        case notchOpened
        case cardDropped
        case confirmed
        case retracting
        case resetting
    }

    @Namespace private var stepPillNamespace

    @State private var currentStep: Step = .storage
    @State private var stepDirection: CGFloat = 1
    @State private var heroEntered: Bool = false
    @State private var isSkipButtonHovered: Bool = false

    // Live looping mini-notch demo state on Screen 2 (auto-cancels when leaving step or closing onboarding)
    @State private var demoPhase: NotchDemoPhase = .idle

    // Real storage configuration drafts synced immediately on user edits
    @State private var draftSyncConfig: DriveSyncConfig = DriveSyncConfig()
    @State private var webDAVPasswordDraft: String = ""
    @State private var showOAuthSetupSheet: Bool = false
    @State private var localActionHint: String?
    @State private var localActionIsError: Bool = false

    public init(
        coordinator: AppCoordinatorStore,
        syncAndAI: SyncAndAIStore,
        onToggleNotchPreview: @escaping () -> Void,
        onFinish: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.syncAndAI = syncAndAI
        self.onToggleNotchPreview = onToggleNotchPreview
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
            Color.clear
                .overlay(alignment: .top) {
                    CharkleWindowDragArea()
                        .frame(height: 44)
                }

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
            currentStep = .storage
            draftSyncConfig = syncAndAI.syncConfig
            await syncAndAI.loadAll()
            draftSyncConfig = syncAndAI.syncConfig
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
        .onChange(of: currentStep) { _, _ in
            localActionHint = nil
            localActionIsError = false
        }
        .onKeyPress(.escape) {
            guard !showOAuthSetupSheet else { return .ignored }
            skipEntireOnboarding()
            return .handled
        }
    }

    private var stepTransition: AnyTransition {
        guard !reduceMotion else {
            return .opacity.animation(CharkleMotion.reducedMotionFade)
        }
        let enterOffset = stepDirection * 24
        let exitOffset = -stepDirection * 24
        return .asymmetric(
            insertion: .opacity
                .combined(with: .offset(x: enterOffset))
                .animation(CharkleMotion.onboardingStepSlide),
            removal: .opacity
                .combined(with: .offset(x: exitOffset))
                .animation(CharkleMotion.exitMd)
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
                    Button {
                        navigate(to: step)
                    } label: {
                        HStack(spacing: 4.5) {
                            if isPast {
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
                Button {
                    skipEntireOnboarding()
                } label: {
                    HStack(spacing: 4) {
                        Text("跳过")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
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
            .frame(width: 96)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            if currentStep == .notchShelf {
                Button {
                    goPrevious()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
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

            Button("跳过") {
                skipEntireOnboarding()
            }
            .buttonStyle(SettingsSecondaryButtonStyle())

            switch currentStep {
            case .storage:
                Button {
                    goNext()
                } label: {
                    HStack(spacing: 5) {
                        Text("下一步")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())

            case .notchShelf:
                Button {
                    finishOnboarding()
                } label: {
                    HStack(spacing: 5) {
                        Text("开始使用")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 11, weight: .semibold))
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
        case .storage:
            storageStep
        case .notchShelf:
            notchShelfStep
        }
    }

    // MARK: - Screen 1: Storage (Welcome Header + Library Location + Local Import Mode)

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
                HStack(spacing: 10) {
                    CharkleBrandMark(size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("欢迎使用 Charkle")
                            .font(CharkleTheme.text(.title, weight: .bold))
                            .tracking(-0.3)
                            .foregroundStyle(.primary)
                        Text("选择素材库存放位置，之后随时可在设置中更改。")
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, 2)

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

    // MARK: - Screen 2: Notch Shelf Introduction

    private var notchShelfStep: some View {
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
                            Text("预览一下")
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
                VStack(alignment: .leading, spacing: 6) {
                    stepHeading(title: "刘海托盘")
                    Text("将鼠标移到屏幕顶部，或按 \(notchKey) 唤出刘海托盘，把文件、图片或链接拖进去即可收纳。")
                        .font(CharkleTheme.text(.body))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 0) {
                    instantSwitchRow(
                        title: "启用刘海托盘",
                        subtitle: "快捷唤出：\(notchKey)",
                        isOn: Binding(
                            get: { coordinator.notchShelfEnabled },
                            set: { coordinator.notchShelfEnabled = $0 }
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
        .task(id: "\(currentStep == .notchShelf)-\(reduceMotion)") {
            guard currentStep == .notchShelf else { return }
            await runNotchDemoLoop()
        }
    }

    private func runNotchDemoLoop() async {
        if reduceMotion {
            demoPhase = .confirmed
            return
        }
        demoPhase = .idle
        while !Task.isCancelled && currentStep == .notchShelf {
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, currentStep == .notchShelf else { break }

            withAnimation(CharkleMotion.notchMorphSpring) {
                demoPhase = .notchOpened
            }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, currentStep == .notchShelf else { break }

            withAnimation(CharkleMotion.enterMd) {
                demoPhase = .cardDropped
            }
            try? await Task.sleep(for: .milliseconds(520))
            guard !Task.isCancelled, currentStep == .notchShelf else { break }

            withAnimation(CharkleMotion.settleStrong) {
                demoPhase = .confirmed
            }
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, currentStep == .notchShelf else { break }

            withAnimation(CharkleMotion.notchMorphSpring) {
                demoPhase = .retracting
            }
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled, currentStep == .notchShelf else { break }

            demoPhase = .resetting
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, currentStep == .notchShelf else { break }

            withAnimation(CharkleMotion.enterSm) {
                demoPhase = .idle
            }
        }
    }

    private var miniNotchAnimatedDemo: some View {
        let isExpanded = reduceMotion || demoPhase == .notchOpened || demoPhase == .cardDropped || demoPhase == .confirmed
        let isConfirmed = reduceMotion || demoPhase == .confirmed || demoPhase == .retracting

        let cardOffset: CGSize = switch demoPhase {
        case .idle, .notchOpened, .resetting:
            CGSize(width: 0, height: 96)
        case .cardDropped:
            CGSize(width: 0, height: 28)
        case .confirmed, .retracting:
            CGSize(width: 0, height: 20)
        }
        let cardOpacity: Double = {
            if reduceMotion { return 0 }
            switch demoPhase {
            case .idle, .notchOpened, .cardDropped: return 1
            case .confirmed, .retracting, .resetting: return 0
            }
        }()
        let cardScale: CGFloat = switch demoPhase {
        case .idle, .notchOpened: 1.0
        case .cardDropped, .confirmed, .retracting: 0.92
        case .resetting: 0.96
        }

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

            // Subtle top-notch housing (interior content stays at fixed final width inside clip so text never reflows mid-spring)
            let notchShape = UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: isExpanded ? CharkleTheme.Radius.cardOuter : CharkleTheme.Radius.sm,
                bottomTrailingRadius: isExpanded ? CharkleTheme.Radius.cardOuter : CharkleTheme.Radius.sm,
                topTrailingRadius: 0,
                style: .continuous
            )
            VStack(spacing: 6) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.20))
                    .frame(width: 26, height: 3.5)
                    .padding(.top, 5)

                HStack(spacing: 6) {
                    Image(systemName: isConfirmed ? "checkmark.circle.fill" : "arrow.down.doc.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isConfirmed ? Color(charkleHex: "#4ADE80") : Color(charkleHex: "#60A5FA"))
                    Text(isConfirmed ? "已收入素材库" : "松手即存")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    (isConfirmed ? Color(charkleHex: "#3D9970") : Color(charkleHex: "#3B82F6")).opacity(0.22),
                    in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                )
                .opacity(isExpanded ? 1 : 0)
                .scaleEffect(isExpanded || reduceMotion ? 1.0 : 0.94, anchor: .top)
            }
            .frame(width: 160, height: 64, alignment: .top)
            .frame(width: isExpanded ? 160 : 64, height: isExpanded ? 64 : 16, alignment: .top)
            .background(Color.black)
            .clipShape(notchShape)
            .shadow(color: Color.black.opacity(0.24), radius: 8, y: 4)

            // Travelling mini inspiration card (static hidden under Reduce Motion)
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(charkleHex: "#3B74E8"), Color(charkleHex: "#2A8F9D")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 36, height: 26)
                .overlay(
                    Image(systemName: "photo")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                )
                .shadow(color: Color.black.opacity(0.18), radius: 6, y: 3)
                .offset(cardOffset)
                .scaleEffect(cardScale)
                .opacity(cardOpacity)
        }
        .frame(height: 156)
        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous))
        .accessibilityHidden(true)
    }

    // MARK: - Reusable Layout Primitives

    private func twoColumnStepLayout<Hero: View, Content: View>(
        @ViewBuilder hero: () -> Hero,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ViewThatFits(in: .horizontal) {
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
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(20)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    content()
                }
                .padding(.vertical, 2)
                .charkleCleanScrollbars(hidden: true)
            }
            .scrollIndicators(.hidden)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
                    .transition(CharkleMotion.originTransition(anchor: .center, scale: 0.92, reduced: reduceMotion))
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
        .padding(.vertical, 10)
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

    private func goNext() {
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
        coordinator.showToast("已跳过首次引导，可在「设置 → 通用」重新查看", icon: "forward.end.fill")
        onFinish()
    }

    private func finishOnboarding() {
        onFinish()
    }

    private func selectStorageMode(_ mode: DriveTransportMode) {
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
}
