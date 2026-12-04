import CharkleCanvas
import CharkleCore
import SwiftUI

/// Composable AI Moodboard Curator Workbench powered by `MoodboardAgentHarness`.
/// Supports combining natural language brief + folder scope + seed images + optional color direction
/// + layout options, live Agent Harness step timeline, sectioned visual preview with per-card
/// lock/exclude controls, and multi-turn conversational refinement before opening the canvas.
public struct MoodboardGeneratorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let coordinator: AppCoordinatorStore
    public let library: LibraryStore
    public let moodboards: MoodboardStore
    public let syncAndAI: SyncAndAIStore

    @State private var promptText: String = ""
    @State private var scopeFolderIDs: Set<UUID> = []
    @State private var selectedSeedIDs: Set<UUID> = []
    @State private var selectedSeedOrder: [UUID] = []
    @State private var selectedPaletteHexes: [String] = []
    @State private var colorTolerance: Double = 26.0
    @State private var preferredCount: Int = 10
    @State private var layoutStyle: EditorialStyle = .magazine
    @State private var includeCuratorNotes: Bool = true
    @State private var autoFocusDetailCrop: Bool = false

    @State private var lockedAssetIDs: Set<UUID> = []
    @State private var excludedAssetIDs: Set<UUID> = []
    @State private var refinementInput: String = ""
    @State private var boardTitle: String = ""

    @State private var showSeedPicker: Bool = false
    @State private var seedFilterQuery: String = ""
    @State private var showColorPicker: Bool = false
    @State private var showTraceExpanded: Bool = true
    @State private var hoveredAssetID: UUID?
    @State private var curationTask: Task<Void, Never>? = nil

    private static let presetPrompts: [String] = [
        "夏日清凉插画与通透蓝天阳光",
        "极简暖调陶艺、纸张肌理与自然光影",
        "瑞士网格排版与高级编辑部视觉",
        "现代暗色数据界面与克制科技感"
    ]

    private static let curatedSwatches: [String] = [
        "#253237", "#4D7E97", "#627A94", "#6B8E76",
        "#B5956B", "#C8B8A6", "#BA6B55", "#C7933B",
        "#1E2024", "#DCDAD4"
    ]

    public init(
        coordinator: AppCoordinatorStore,
        library: LibraryStore,
        moodboards: MoodboardStore,
        syncAndAI: SyncAndAIStore
    ) {
        self.coordinator = coordinator
        self.library = library
        self.moodboards = moodboards
        self.syncAndAI = syncAndAI
    }

    private var isTypeSafeReady: Bool {
        syncAndAI.typeSafeConfig.enabled && syncAndAI.hasStoredTypeSafeKey
    }

    private var isGenerativeProviderReady: Bool {
        let cfg = syncAndAI.aiConfig
        switch cfg.provider {
        case .disabled:
            return false
        case .chatGPTSubscription:
            return syncAndAI.chatGPTSession.status == .connected && syncAndAI.chatGPTSession.sharingEnabled
        case .gemini:
            return syncAndAI.hasStoredAIKey
        case .openAICompatible:
            let trimmedBase = cfg.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let isLocalHost = trimmedBase.lowercased().contains("localhost") || trimmedBase.contains("127.0.0.1")
            return !trimmedBase.isEmpty && (syncAndAI.hasStoredAIKey || isLocalHost)
        }
    }

    private var isCloudAIReady: Bool {
        isGenerativeProviderReady || isTypeSafeReady
    }

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    private var activeProviderBadge: String {
        let hasGenerative = isGenerativeProviderReady
        if !hasGenerative && isTypeSafeReady {
            return "视觉定位"
        }
        guard hasGenerative else { return "离线模式" }
        let suffix = isTypeSafeReady ? " + 精排" : ""
        switch syncAndAI.aiConfig.provider {
        case .disabled: return isTypeSafeReady ? "视觉定位" : "离线模式"
        case .chatGPTSubscription: return "ChatGPT\(suffix)"
        case .gemini: return "Gemini\(suffix)"
        case .openAICompatible:
            let base = syncAndAI.aiConfig.baseURL.lowercased()
            if base.contains("localhost") || base.contains("127.0.0.1") {
                return "本地 Ollama\(suffix)"
            }
            return "云端 AI\(suffix)"
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            HStack(spacing: 0) {
                leftBriefStudio
                    .frame(width: 348)

                Divider()

                rightAgentWorkbench
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            footerBar
        }
        .frame(minWidth: 740, idealWidth: 900, maxWidth: 960, minHeight: 560, idealHeight: 640, maxHeight: 700)
        .background(CharkleTheme.galleryGround(for: colorScheme))
        .onAppear {
            switch coordinator.generatorInitialEntry {
            case .selection:
                if !library.selectedAssetIDs.isEmpty {
                    let picked = Array(library.selectedAssetIDs.prefix(16))
                    selectedSeedOrder = picked
                    selectedSeedIDs = Set(picked)
                    if picked.count > 10 {
                        preferredCount = 16
                    }
                    showSeedPicker = true
                }
            case .seedAssets:
                if !library.selectedAssetIDs.isEmpty {
                    let picked = Array(library.selectedAssetIDs.prefix(4))
                    selectedSeedOrder = picked
                    selectedSeedIDs = Set(picked)
                }
                showSeedPicker = true
            case .palette:
                showColorPicker = true
                if selectedPaletteHexes.isEmpty, let primary = library.primarySelectedAsset {
                    selectedPaletteHexes = Array(primary.dominantColors.prefix(3).map { $0.hex.uppercased() })
                }
            case .prompt:
                if !library.selectedAssetIDs.isEmpty {
                    let picked = Array(library.selectedAssetIDs.prefix(4))
                    selectedSeedOrder = picked
                    selectedSeedIDs = Set(picked)
                    showSeedPicker = true
                }
            }
            if case .folder(let folderID) = coordinator.selectedDestination {
                scopeFolderIDs = [folderID]
            }
            if let existingProp = moodboards.proposal, boardTitle.isEmpty {
                boardTitle = existingProp.draftDocument.title
            }
        }
        .onDisappear {
            curationTask?.cancel()
            curationTask = nil
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                CharkleIcon("sparkle-board", style: .layered, size: 24)
                Text("AI 情绪板")
                    .font(CharkleTheme.text(.headline, weight: .semibold))
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(isCloudAIReady ? CharkleTheme.positive(for: colorScheme) : CharkleTheme.warning(for: colorScheme))
                    .frame(width: 7, height: 7)
                Text(activeProviderBadge)
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                if !isCloudAIReady {
                    Button("开启") {
                        dismiss()
                        coordinator.openSettings(tab: .ai)
                    }
                    .buttonStyle(.charkle(.standard, size: .xs))
                    .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: Capsule(style: .continuous))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Left Composable Brief Studio

    private var leftBriefStudio: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                // 1. Prompt Brief
                VStack(alignment: .leading, spacing: 8) {
                    Text("灵感方向")
                        .font(CharkleTheme.text(.body, weight: .semibold))

                    TextField("输入主题或氛围关键词…", text: $promptText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(CharkleTheme.text(.caption))
                        .lineLimit(3...5)

                    CharkleFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(Self.presetPrompts, id: \.self) { sample in
                            Button {
                                promptText = sample
                            } label: {
                                Text(sample)
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(CharkleTheme.surfaceElevated(for: colorScheme), in: Capsule(style: .continuous))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(CharkleTheme.hairline(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
                                    )
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                        }
                    }
                }

                Divider()

                // 2. Folder Scope (Multi-Select Composable)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("文件夹范围")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                        Spacer()
                        Text(scopeFolderIDs.isEmpty ? "全库" : "已选 \(scopeFolderIDs.count) 个")
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                    }

                    CharkleHierarchicalFolderScopeTree(
                        folders: library.folders,
                        selectedFolderIDs: $scopeFolderIDs
                    )
                }

                Divider()

                // 3. Optional Seed Images (always includes pre-selected seeds + optional search filter)
                CharkleDisclosureGroup(isExpanded: $showSeedPicker) {
                    let candidates = resolvedSeedPickerAssets()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            TextField("筛选种子图…", text: $seedFilterQuery)
                                .textFieldStyle(.plain)
                                .font(CharkleTheme.text(.caption))
                            if !seedFilterQuery.isEmpty {
                                Button {
                                    seedFilterQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            if !selectedSeedIDs.isEmpty {
                                Button("清空") {
                                    selectedSeedIDs.removeAll()
                                    selectedSeedOrder.removeAll()
                                }
                                    .font(CharkleTheme.text(.caption))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            CharkleTheme.surfaceElevated(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                                .strokeBorder(
                                    CharkleTheme.hairline(for: colorScheme),
                                    lineWidth: reduceTransparency ? 1.0 : CharkleTheme.hairlineWidth
                                )
                        )

                        if candidates.isEmpty {
                            Text("未找到匹配的种子素材")
                                .font(CharkleTheme.text(.caption))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                                spacing: 6
                            ) {
                                ForEach(candidates) { asset in
                                    let isPicked = selectedSeedIDs.contains(asset.id)
                                    Button {
                                        if isPicked {
                                            selectedSeedIDs.remove(asset.id)
                                            selectedSeedOrder.removeAll { $0 == asset.id }
                                        } else {
                                            let cap = max(4, preferredCount)
                                            while selectedSeedOrder.count >= cap {
                                                let oldest = selectedSeedOrder.removeFirst()
                                                selectedSeedIDs.remove(oldest)
                                            }
                                            selectedSeedOrder.append(asset.id)
                                            selectedSeedIDs.insert(asset.id)
                                        }
                                    } label: {
                                        ZStack(alignment: .topTrailing) {
                                            AssetThumbnailSurface(
                                                asset: asset,
                                                loader: library.thumbnailLoader,
                                                tier: .grid520,
                                                cornerRadius: CharkleTheme.Radius.chip
                                            )
                                            .frame(height: 64)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                                                    .strokeBorder(isPicked ? activeAccent : Color.clear, lineWidth: 2)
                                            )
                                            if isPicked {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(activeAccent)
                                                    .background(Circle().fill(Color.white).padding(1))
                                                    .padding(4)
                                                    .transition(CharkleMotion.originTransition(anchor: .topTrailing, scale: 0.92, reduced: reduceMotion))
                                            }
                                        }
                                        .animation(CharkleMotion.accessible(CharkleMotion.microOvershoot, reduced: reduceMotion), value: isPicked)
                                    }
                                    .buttonStyle(CharkleTactileButtonStyle())
                                    .charkleTooltip(asset.title, group: "generator-seeds", edge: .top)
                                }
                            }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    HStack {
                        Text("种子图")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                        Spacer()
                        Text(selectedSeedIDs.isEmpty ? "可选" : "已选 \(selectedSeedIDs.count) 张")
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(selectedSeedIDs.isEmpty ? Color.secondary : activeAccent)
                    }
                }

                Divider()

                // 4. Optional Color Direction
                CharkleDisclosureGroup(isExpanded: $showColorPicker) {
                    VStack(alignment: .leading, spacing: 10) {
                        CharkleFlowLayout(spacing: 7, lineSpacing: 7) {
                            ForEach(Self.curatedSwatches, id: \.self) { hex in
                                let active = selectedPaletteHexes.contains(hex)
                                Button {
                                    if active {
                                        selectedPaletteHexes.removeAll { $0 == hex }
                                    } else {
                                        if selectedPaletteHexes.count >= 3 { selectedPaletteHexes.removeFirst() }
                                        selectedPaletteHexes.append(hex)
                                    }
                                } label: {
                                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                                        .fill(Color(charkleHex: hex))
                                        .frame(width: 28, height: 28)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                                                .strokeBorder(
                                                    active ? activeAccent : Color.primary.opacity(0.14),
                                                    lineWidth: active ? 2 : CharkleTheme.hairlineWidth
                                                )
                                        )
                                }
                                .buttonStyle(CharkleTactileButtonStyle())
                                .charkleTooltip(hex, group: "generator-swatches", edge: .top)
                            }
                        }

                        if !selectedPaletteHexes.isEmpty {
                            HStack(spacing: 8) {
                                Text("精确")
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                                Slider(value: $colorTolerance, in: 12...46, step: 2)
                                Text("宽松")
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    HStack {
                        Text("色彩倾向")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                        Spacer()
                        if selectedPaletteHexes.isEmpty {
                            Text("可选")
                                .font(CharkleTheme.text(.caption))
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 3) {
                                ForEach(selectedPaletteHexes, id: \.self) { hex in
                                    Circle()
                                        .fill(Color(charkleHex: hex))
                                        .frame(width: 11, height: 11)
                                }
                            }
                        }
                    }
                }

                Divider()

                // 5. Composition & Layout Controls
                VStack(alignment: .leading, spacing: 10) {
                    Text("布局")
                        .font(CharkleTheme.text(.caption, weight: .semibold))

                    HStack {
                        Text("构图")
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $layoutStyle) {
                            ForEach(EditorialStyle.allCases, id: \.self) { style in
                                Text(style.localizedLabel).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 204)
                    }

                    HStack {
                        Text("数量")
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $preferredCount) {
                            Text("6 张").tag(6)
                            Text("10 张").tag(10)
                            Text("16 张").tag(16)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 204)
                    }

                    Toggle(isOn: $includeCuratorNotes) {
                        Text("附带分区与便签")
                            .font(CharkleTheme.text(.caption))
                    }
                    .toggleStyle(.checkbox)

                    Toggle(isOn: $autoFocusDetailCrop) {
                        Text("局部细节特写")
                            .font(CharkleTheme.text(.caption))
                    }
                    .toggleStyle(.checkbox)
                    .disabled(!isTypeSafeReady)
                    .charkleTooltip(
                        isTypeSafeReady ? "按主题自动局部裁切主图" : "需在「设置 → AI 智能」中开启视觉定位",
                        group: "generator-options",
                        edge: .top
                    )
                }

                // 6. Curation Preview Trigger (standard style so bottom-right "创建情绪板" remains the sole primary accent CTA)
                Button {
                    excludedAssetIDs.removeAll()
                    lockedAssetIDs = selectedSeedIDs
                    startCuration(refinement: nil)
                } label: {
                    HStack(spacing: 7) {
                        if moodboards.isGeneratingProposal {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: isCloudAIReady ? "sparkles" : "wand.and.stars")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        Text(
                            moodboards.isGeneratingProposal
                                ? "正在生成方案…"
                                : (moodboards.proposal != nil ? "重新生成" : "生成方案")
                        )
                    }
                }
                .buttonStyle(.charkle(.standard, size: .md, fullWidth: true))
                .disabled(moodboards.isGeneratingProposal)
            }
            .padding(18)
            .charkleCleanScrollbars(hidden: false)
        }
    }

    // MARK: - Right Agent Harness Workbench & Live Sectioned Preview

    private var rightAgentWorkbench: some View {
        let hasProposal = moodboards.proposal != nil
        let showTimeline = !moodboards.agentTrace.isEmpty || moodboards.isGeneratingProposal

        return VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    // Live / Completed Agent Harness Timeline
                    if showTimeline {
                        agentTimelineCard
                            .transition(CharkleMotion.originTransition(anchor: .top, scale: 0.97, reduced: reduceMotion))
                    }

                    if let err = moodboards.lastError {
                        let warn = CharkleTheme.warning(for: colorScheme)
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(warn)
                            Text(err)
                                .font(CharkleTheme.text(.caption))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                        }
                        .padding(10)
                        .background(warn.opacity(0.10), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous))
                        .transition(CharkleMotion.originTransition(anchor: .top, scale: 0.97, reduced: reduceMotion))
                    }

                    if let prop = moodboards.proposal {
                        VStack(alignment: .leading, spacing: 14) {
                            curatedProposalView(prop)
                        }
                        .transition(CharkleMotion.revealTransition(offsetY: 8, reduced: reduceMotion))
                    } else if !moodboards.isGeneratingProposal {
                        emptyWorkbenchPlaceholder
                            .transition(.opacity)
                    }
                }
                .padding(18)
                .charkleCleanScrollbars(hidden: false)
                .animation(CharkleMotion.enterExit(showTimeline, reduced: reduceMotion), value: showTimeline)
                .animation(CharkleMotion.accessible(CharkleMotion.enterSm, reduced: reduceMotion), value: moodboards.lastError)
                .animation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion), value: moodboards.proposal?.draftDocument.updatedAt)
            }

            // Multi-Turn Refinement Steering Bar (visible once a draft exists)
            if hasProposal {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12))
                            .foregroundStyle(activeAccent)
                        TextField("输入微调关键词…", text: $refinementInput)
                            .textFieldStyle(.plain)
                            .font(CharkleTheme.text(.caption))
                            .onSubmit { triggerRefinement() }
                        Button("微调") {
                            triggerRefinement()
                        }
                        .buttonStyle(.charkle(.standard, size: .xs))
                        .fixedSize()
                        .disabled(moodboards.isGeneratingProposal || refinementInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(CharkleTheme.surfaceElevated(for: colorScheme))
                }
                .transition(CharkleMotion.originTransition(anchor: .bottom, scale: 0.97, reduced: reduceMotion))
            }
        }
        .animation(CharkleMotion.enterExit(hasProposal, reduced: reduceMotion), value: hasProposal)
    }

    private var agentTimelineCard: some View {
        CharkleDisclosureGroup(
            isExpanded: $showTraceExpanded,
            headerVerticalPadding: 4,
            headerHorizontalPadding: 6,
            negativeHorizontalBleed: 6
        ) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(moodboards.agentTrace) { step in
                    HStack(alignment: .top, spacing: 8) {
                        ZStack {
                            switch step.status {
                            case .running:
                                ProgressView()
                                    .controlSize(.mini)
                                    .transition(.opacity)
                            case .done:
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(CharkleTheme.positive(for: colorScheme))
                                    .transition(CharkleMotion.originTransition(anchor: .center, scale: 0.92, reduced: reduceMotion))
                            case .warning:
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundStyle(CharkleTheme.warning(for: colorScheme))
                                    .transition(CharkleMotion.originTransition(anchor: .center, scale: 0.92, reduced: reduceMotion))
                            }
                        }
                        .font(.system(size: 12))
                        .frame(width: 15, height: 15)
                        .padding(.top, 1)
                        .animation(CharkleMotion.accessible(CharkleMotion.microOvershoot, reduced: reduceMotion), value: step.status)

                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(step.title)
                                .font(CharkleTheme.text(.caption, weight: .semibold))
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .transition(CharkleMotion.revealTransition(offsetY: 6, reduced: reduceMotion))
                }
            }
            .padding(.top, 6)
            .animation(CharkleMotion.accessible(CharkleMotion.enterSm, reduced: reduceMotion), value: moodboards.agentTrace)
        } label: {
            HStack(spacing: 6) {
                if moodboards.isGeneratingProposal {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "cpu")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(activeAccent)
                }
                Text(moodboards.isGeneratingProposal ? "正在生成方案…" : "生成步骤（\(moodboards.agentTrace.count)）")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                Spacer()
            }
        }
        .padding(12)
        .background(CharkleTheme.surfaceElevated(for: colorScheme), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous)
                .strokeBorder(CharkleTheme.hairline(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
        )
    }

    @ViewBuilder
    private func curatedProposalView(_ prop: MoodboardProposal) -> some View {
        let scoredByID = Dictionary(
            prop.primaryMatches.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let visiblePrimaryCount = prop.primaryMatches.filter { !excludedAssetIDs.contains($0.id) }.count

        // Curator Art-Direction Summary + Palette + Rejections
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(prop.draftDocument.title)
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                Spacer()
                Text("入选 \(visiblePrimaryCount) 张，候选池 +\(prop.candidatePool.count)")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if !prop.curatedSummary.isEmpty {
                Text(prop.curatedSummary)
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !prop.extractedPalette.isEmpty {
                HStack(spacing: 4) {
                    ForEach(prop.extractedPalette.prefix(6), id: \.hex) { swatch in
                        RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardInnerBadge, style: .continuous)
                            .fill(Color(charkleHex: swatch.hex))
                            .frame(height: 22)
                            .overlay(
                                RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardInnerBadge, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: CharkleTheme.hairlineWidth)
                            )
                            .charkleTooltip(swatch.hex, group: "generator-proposal-palette", edge: .top)
                    }
                }
            }

            if let rejected = prop.rejectedSummary, !rejected.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(rejected)
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .background(CharkleTheme.surfaceElevated(for: colorScheme), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous)
                .strokeBorder(CharkleTheme.hairline(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
        )

        if !excludedAssetIDs.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "minus.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("已排除 \(excludedAssetIDs.count) 张素材")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("撤销排除") {
                    excludedAssetIDs.removeAll()
                }
                .buttonStyle(.charkle(.subtle, size: .xs))
                Button("重新补位") {
                    startCuration(refinement: "已剔除刚才排除的素材，请保持整体和谐并按需补位")
                }
                .buttonStyle(.charkle(.standard, size: .xs))
                .disabled(moodboards.isGeneratingProposal)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(CharkleTheme.surfaceElevated(for: colorScheme), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                    .strokeBorder(
                        CharkleTheme.hairline(for: colorScheme),
                        lineWidth: reduceTransparency ? 1.0 : CharkleTheme.hairlineWidth
                    )
            )
        }

        if prop.primaryMatches.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.secondary)
                Text("未找到匹配素材")
                    .font(CharkleTheme.text(.body, weight: .semibold))
                Text("可调整关键词或放宽目录范围")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        } else {
            let displaySections: [MoodboardSectionDraft] = prop.sections.isEmpty
                ? [MoodboardSectionDraft(title: "精选画面", assetIDs: prop.primaryMatches.map(\.id))]
                : prop.sections

            ForEach(displaySections) { section in
                let visibleIDs = section.assetIDs.filter { !excludedAssetIDs.contains($0) && scoredByID[$0] != nil }
                if !visibleIDs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(sectionTintColor(section.tint))
                                .frame(width: 8, height: 8)
                            Text(section.title)
                                .font(CharkleTheme.text(.body, weight: .semibold))
                            if !section.rationale.isEmpty {
                                Text(section.rationale)
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text("\(visibleIDs.count) 张")
                                .font(CharkleTheme.text(.caption))
                                .foregroundStyle(.tertiary)
                        }

                        let heroSet = Set(section.heroAssetIDs)
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)
                            ],
                            spacing: 10
                        ) {
                            ForEach(visibleIDs, id: \.self) { assetID in
                                if let scored = scoredByID[assetID] {
                                    curatedPreviewTile(scored: scored, isHero: heroSet.contains(assetID))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func curatedPreviewTile(scored: ScoredAsset, isHero: Bool) -> some View {
        let isLocked = lockedAssetIDs.contains(scored.id)
        let isHovered = hoveredAssetID == scored.id

        return ZStack {
            AssetThumbnailSurface(
                asset: scored.asset,
                loader: library.thumbnailLoader,
                tier: .grid520,
                cornerRadius: CharkleTheme.Radius.popoverInner
            )
            .frame(height: 118)
            .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous)
                    .strokeBorder(
                        isLocked ? activeAccent : CharkleTheme.hairline(for: colorScheme),
                        lineWidth: isLocked ? 2 : CharkleTheme.hairlineWidth
                    )
            )

            // Top-left Hero badge
            VStack {
                HStack {
                    if isHero {
                        Text("主视觉")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(activeAccent.opacity(0.92), in: Capsule(style: .continuous))
                    }
                    Spacer()

                    // Lock / Exclude controls on hover (or when locked)
                    if isHovered || isLocked {
                        HStack(spacing: 4) {
                            Button {
                                withAnimation(CharkleMotion.accessible(CharkleMotion.microOvershoot, reduced: reduceMotion)) {
                                    if isLocked { lockedAssetIDs.remove(scored.id) }
                                    else { lockedAssetIDs.insert(scored.id) }
                                }
                            } label: {
                                Image(systemName: isLocked ? "lock.fill" : "lock.open")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 22, height: 22)
                                    .background(isLocked ? activeAccent : Color.black.opacity(0.62), in: Circle())
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                            .charkleTooltip(isLocked ? "取消锁定" : "锁定保留", group: "generator-preview-tile", edge: .top)

                            Button {
                                lockedAssetIDs.remove(scored.id)
                                selectedSeedIDs.remove(scored.id)
                                selectedSeedOrder.removeAll { $0 == scored.id }
                                excludedAssetIDs.insert(scored.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 22, height: 22)
                                    .background(Color.black.opacity(0.62), in: Circle())
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                            .charkleTooltip("排除此素材", group: "generator-preview-tile", edge: .top)
                        }
                        .transition(.opacity)
                    }
                }
                .padding(6)

                Spacer()

                if let reason = scored.matchReasons.first, !reason.isEmpty {
                    HStack {
                        Text(reason)
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.60), in: Capsule(style: .continuous))
                        Spacer()
                    }
                    .padding(6)
                }
            }
        }
        .onHover { hovering in
            withAnimation(CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion)) {
                hoveredAssetID = hovering ? scored.id : (hoveredAssetID == scored.id ? nil : hoveredAssetID)
            }
        }
    }

    private var emptyWorkbenchPlaceholder: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous)
                    .strokeBorder(
                        CharkleTheme.hairline(for: colorScheme),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 5])
                    )
                    .frame(width: 220, height: 140)
                    .background(
                        RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous)
                            .fill(CharkleTheme.surfaceElevated(for: colorScheme).opacity(0.55))
                    )

                VStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("生成预览")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 108)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 12) {
            TextField("情绪板名称…", text: $boardTitle)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)

            if let prop = moodboards.proposal {
                HStack(spacing: 6) {
                    Image(systemName: prop.usedCloudAI ? "sparkles" : "desktopcomputer")
                        .font(.system(size: 10.5))
                    Text(prop.usedCloudAI ? "云端 AI" : "离线生成")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: Capsule(style: .continuous))
            }

            Spacer()

            Button("取消") {
                curationTask?.cancel()
                curationTask = nil
                moodboards.proposal = nil
                moodboards.agentTrace = []
                dismiss()
            }
            .buttonStyle(.charkle(.standard, size: .sm))
            .keyboardShortcut(.cancelAction)

            Button("创建情绪板") {
                curationTask?.cancel()
                curationTask = Task {
                    if moodboards.proposal == nil {
                        await runCuration(refinement: nil)
                    } else if !excludedAssetIDs.isEmpty, var prop = moodboards.proposal {
                        // Directly remove excluded nodes even if harness marked seed nodes as locked,
                        // and prune orphan connectors & primaryMatches so excluded seeds never leak onto the new board.
                        let excludedNodeIDs = Set(prop.draftDocument.nodes.compactMap { node -> UUID? in
                            guard let aid = node.referencedAssetID, excludedAssetIDs.contains(aid) else { return nil }
                            return node.id
                        })
                        if !excludedNodeIDs.isEmpty {
                            prop.draftDocument.nodes.removeAll { excludedNodeIDs.contains($0.id) }
                            let remainingIDs = Set(prop.draftDocument.nodes.map(\.id))
                            prop.draftDocument.connectors.removeAll {
                                !remainingIDs.contains($0.fromNodeID) || !remainingIDs.contains($0.toNodeID)
                            }
                            prop.primaryMatches.removeAll { excludedAssetIDs.contains($0.id) }
                            moodboards.proposal = prop
                        }
                    }
                    guard !Task.isCancelled else { return }
                    let finalTitle = boardTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? (moodboards.proposal?.draftDocument.title ?? "新情绪板")
                        : boardTitle
                    let subtitle = moodboards.proposal?.draftDocument.subtitle.isEmpty == false
                        ? (moodboards.proposal?.draftDocument.subtitle ?? promptText)
                        : promptText
                    coordinator.guardLeavingActiveMoodboardIfNeeded(
                        onPromptWillShow: {
                            dismiss()
                        },
                        onProceed: {
                            Task {
                                if let created = await moodboards.confirmProposal(title: finalTitle, subtitle: subtitle) {
                                    coordinator.openMoodboard(created.id)
                                    coordinator.showToast("已创建「\(created.title)」", icon: "sparkles.rectangle.stack")
                                    dismiss()
                                }
                            }
                        }
                    )
                }
            }
            .buttonStyle(.charkle(.accent, size: .sm))
            .disabled(
                moodboards.isGeneratingProposal
                    || (moodboards.proposal != nil
                        && (moodboards.proposal?.primaryMatches.filter { !excludedAssetIDs.contains($0.id) }.isEmpty == true))
            )
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
    }

    // MARK: - Actions

    private func startCuration(refinement: String?) {
        curationTask?.cancel()
        curationTask = Task {
            await runCuration(refinement: refinement)
        }
    }

    private func triggerRefinement() {
        let instruction = refinementInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty, !moodboards.isGeneratingProposal else { return }
        refinementInput = ""
        startCuration(refinement: instruction)
    }

    private func runCuration(refinement: String?) async {
        showTraceExpanded = true
        let req = MoodboardCurationRequest(
            prompt: promptText.trimmingCharacters(in: .whitespacesAndNewlines),
            seedAssetIDs: Array(selectedSeedIDs),
            scopeFolderIDs: Array(scopeFolderIDs),
            targetPalette: selectedPaletteHexes.map { LabColor.fromHex($0) },
            colorTolerance: colorTolerance,
            preferredCount: preferredCount,
            candidateCount: 24,
            layoutStyle: layoutStyle,
            useFreeformLayout: true,
            includeCuratorNotes: includeCuratorNotes,
            excludedAssetIDs: Array(excludedAssetIDs),
            lockedAssetIDs: Array(lockedAssetIDs),
            existingBoard: refinement != nil ? moodboards.proposal?.draftDocument : nil,
            refinementInstruction: refinement,
            autoFocusDetailCrop: autoFocusDetailCrop && isTypeSafeReady
        )
        await moodboards.curateProposal(req)
        guard !Task.isCancelled else { return }
        if let prop = moodboards.proposal {
            // Clear excluded banner once replacement curation returns a fresh proposal without those excluded assets
            let remainingInProposal = Set(prop.primaryMatches.map(\.id))
            if excludedAssetIDs.isDisjoint(with: remainingInProposal) {
                excludedAssetIDs.removeAll()
            }
            if boardTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || refinement == nil {
                boardTitle = prop.draftDocument.title
            }
            if prop.cachedVisualInsightsCount > 0 {
                await library.refreshAssets()
            }
        }
    }

    private func resolvedSeedPickerAssets() -> [AssetRecord] {
        let query = seedFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var ordered: [AssetRecord] = []
        var seen = Set<UUID>()

        // Always prepend pre-selected seeds in stable selection order (even if older than the 18 most recent assets)
        let orderedSeedIDs = selectedSeedOrder.filter { selectedSeedIDs.contains($0) }
            + selectedSeedIDs.subtracting(selectedSeedOrder).sorted(by: { $0.uuidString < $1.uuidString })
        for id in orderedSeedIDs {
            if let asset = library.allAssetsByID[id], !asset.isTrashed, seen.insert(asset.id).inserted {
                ordered.append(asset)
            }
        }

        if query.isEmpty {
            for asset in library.cachedRecentActivityAssets where !asset.isTrashed {
                if seen.insert(asset.id).inserted {
                    ordered.append(asset)
                }
                if ordered.count >= max(18, selectedSeedIDs.count) { break }
            }
        } else {
            let matching = library.allAssetsByID.values
                .filter { asset in
                    guard !asset.isTrashed, !seen.contains(asset.id) else { return false }
                    if asset.title.lowercased().contains(query) { return true }
                    return asset.tags.contains { $0.lowercased().contains(query) }
                }
                .sorted { $0.updatedAt > $1.updatedAt }
            for asset in matching.prefix(24) where seen.insert(asset.id).inserted {
                ordered.append(asset)
            }
        }
        return ordered
    }

    private func sectionTintColor(_ tint: GroupTint) -> Color {
        GroupTintPalette.accent(for: tint)
    }
}
