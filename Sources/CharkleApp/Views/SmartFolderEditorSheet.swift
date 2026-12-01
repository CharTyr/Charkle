import CharkleCanvas
import CharkleCore
import SwiftUI

/// Clean Gallery-First rule builder modal for creating or editing a Smart Folder
/// (matching tags, description/keywords, multiple specific colors, media kinds, and rating).
public struct SmartFolderEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource

    public let library: LibraryStore
    public let existing: SmartFolderRecord?
    public let onSave: (SmartFolderRecord) -> Void

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    private var colorToleranceLabel: String {
        if colorTolerance <= 18 { return "精准" }
        if colorTolerance <= 32 { return "适中" }
        return "宽松"
    }

    @State private var name: String
    @State private var matchMode: SmartFolderRule.MatchMode
    @State private var selectedTags: [String]
    @State private var customTagInput: String = ""
    @State private var descriptionQuery: String
    @State private var selectedColorHexes: [String]
    @State private var colorTolerance: Double
    @State private var customPickerColor: Color = Color(charkleHex: "#3B82F6")
    @State private var selectedKinds: Set<MediaKind>
    @State private var minRating: Int
    @State private var cachedLiveMatchCount: Int = 0

    private let quickPalette: [String] = [
        "#E11D48", "#F97316", "#F59E0B", "#10B981",
        "#06B6D4", "#3B82F6", "#4E7D96", "#EC4899",
        "#18181B", "#71717A", "#E4E4E7", "#FFFFFF"
    ]

    public init(
        library: LibraryStore,
        existing: SmartFolderRecord?,
        onSave: @escaping (SmartFolderRecord) -> Void
    ) {
        self.library = library
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _matchMode = State(initialValue: existing?.rule.matchMode ?? .all)
        _selectedTags = State(initialValue: existing?.rule.tags ?? [])
        _descriptionQuery = State(initialValue: existing?.rule.descriptionQuery ?? "")
        _selectedColorHexes = State(initialValue: existing?.rule.colorHexes ?? [])
        _colorTolerance = State(initialValue: existing?.rule.colorTolerance ?? 24.0)
        _selectedKinds = State(initialValue: Set(existing?.rule.mediaKinds ?? []))
        _minRating = State(initialValue: existing?.rule.minRating ?? 0)
    }

    private var draftRule: SmartFolderRule {
        SmartFolderRule(
            matchMode: matchMode,
            tags: selectedTags,
            descriptionQuery: descriptionQuery.trimmingCharacters(in: .whitespacesAndNewlines),
            colorHexes: selectedColorHexes,
            colorTolerance: colorTolerance,
            mediaKinds: Array(selectedKinds).sorted { $0.rawValue < $1.rawValue },
            minRating: minRating
        )
    }

    private var liveMatchCount: Int {
        library.matchingCount(for: draftRule)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                CharkleIcon("smart-folder", style: .duotone, size: 22, isActive: true)
                Text(existing == nil ? "新建智能文件夹" : "编辑智能文件夹")
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                Spacer()
                Text("匹配 \(cachedLiveMatchCount) 项")
                    .font(CharkleTheme.text(.caption, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(cachedLiveMatchCount > 0 ? activeAccent : .secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        (cachedLiveMatchCount > 0 ? activeAccent.opacity(0.12) : Color.primary.opacity(0.06)),
                        in: Capsule(style: .continuous)
                    )
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Name + Match Mode
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            fieldLabel("名称")
                            TextField("输入名称…", text: $name)
                                .textFieldStyle(.roundedBorder)
                                .font(CharkleTheme.text(.body))
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            fieldLabel("匹配方式")
                            Picker("", selection: $matchMode) {
                                ForEach(SmartFolderRule.MatchMode.allCases, id: \.self) { mode in
                                    Text(mode.localizedLabel).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 196)
                        }
                    }

                    // Condition 1: Tags
                    ruleCard(title: "标签") {
                        VStack(alignment: .leading, spacing: 10) {
                            if !selectedTags.isEmpty {
                                CharkleFlowLayout(spacing: 6, lineSpacing: 6) {
                                    ForEach(selectedTags, id: \.self) { tag in
                                        HStack(spacing: 4) {
                                            Text("#\(tag)")
                                                .font(CharkleTheme.text(.caption, weight: .medium))
                                            Button {
                                                selectedTags.removeAll { $0 == tag }
                                            } label: {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 8.5, weight: .bold))
                                            }
                                            .accessibilityLabel("移除标签 \(tag)")
                                            .buttonStyle(.plain)
                                        }
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(activeAccent, in: Capsule(style: .continuous))
                                    }
                                }
                            }

                            HStack(alignment: .top, spacing: 8) {
                                CharkleTagAutocompleteField(
                                    placeholder: "输入标签后回车…",
                                    text: $customTagInput,
                                    libraryTags: library.tagCounts,
                                    recentTagNames: library.recentTagNames,
                                    tagUsageFrequency: library.tagUsageFrequencies,
                                    excludedTags: selectedTags,
                                    showRecentWhenEmpty: false,
                                    resetID: selectedTags.count
                                ) { tags in
                                    appendSelectedTags(tags)
                                }
                                Button("添加") { addCustomTag() }
                                    .buttonStyle(.charkle(.standard, size: .xs))
                                    .frame(height: 28)
                                    .disabled(customTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }

                            let quickTags = library.topTenSidebarTags.filter { tc in
                                !selectedTags.contains { $0.caseInsensitiveCompare(tc.name) == .orderedSame }
                            }
                            if !quickTags.isEmpty {
                                CharkleFlowLayout(spacing: 5, lineSpacing: 5) {
                                    ForEach(quickTags) { tc in
                                        Button {
                                            selectedTags.append(tc.name)
                                        } label: {
                                            Text("+ #\(tc.name)")
                                                .font(CharkleTheme.text(.caption, weight: .medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    // Condition 2: Description / Keywords
                    ruleCard(title: "关键词") {
                        TextField("输入关键词，空格分隔…", text: $descriptionQuery)
                            .textFieldStyle(.roundedBorder)
                            .font(CharkleTheme.text(.body))
                    }

                    // Condition 3: Specific Colors
                    ruleCard(title: "颜色") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 7) {
                                ForEach(quickPalette, id: \.self) { hex in
                                    let active = selectedColorHexes.contains { $0.caseInsensitiveCompare(hex) == .orderedSame }
                                    Button {
                                        toggleColor(hex)
                                    } label: {
                                        Circle()
                                            .fill(Color(charkleHex: hex))
                                            .frame(width: 22, height: 22)
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(
                                                        active ? activeAccent : Color.primary.opacity(0.18),
                                                        lineWidth: active ? 2 : CharkleTheme.hairlineWidth
                                                    )
                                            )
                                            .overlay {
                                                if active {
                                                    Image(systemName: "checkmark")
                                                        .font(.system(size: 9.5, weight: .bold))
                                                        .foregroundStyle(Color.charkleIsLightHex(hex) ? .black : .white)
                                                }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                    .help(hex)
                                }

                                Spacer(minLength: 4)

                                ColorPicker("", selection: $customPickerColor, supportsOpacity: false)
                                    .labelsHidden()
                                Button("添加") {
                                    if let hex = customPickerColor.charkleHexString {
                                        if !selectedColorHexes.contains(where: { $0.caseInsensitiveCompare(hex) == .orderedSame }) {
                                            selectedColorHexes.append(hex)
                                        }
                                    }
                                }
                                .buttonStyle(.charkle(.standard, size: .xs))
                            }

                            if !selectedColorHexes.isEmpty {
                                CharkleFlowLayout(spacing: 6, lineSpacing: 6) {
                                    ForEach(selectedColorHexes, id: \.self) { hex in
                                        HStack(spacing: 5) {
                                            Circle()
                                                .fill(Color(charkleHex: hex))
                                                .frame(width: 11, height: 11)
                                            Text(hex)
                                                .font(CharkleTheme.text(.caption, weight: .medium, design: .monospaced))
                                            Button {
                                                selectedColorHexes.removeAll { $0 == hex }
                                            } label: {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 8, weight: .bold))
                                            }
                                            .accessibilityLabel("移除颜色 \(hex)")
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
                                    }
                                }

                                HStack(spacing: 10) {
                                    Text("色彩容差")
                                        .font(CharkleTheme.text(.caption))
                                        .foregroundStyle(.secondary)
                                    Slider(value: $colorTolerance, in: 10...48, step: 2)
                                        .frame(width: 180)
                                    Text("\(colorToleranceLabel) \(Int(colorTolerance))")
                                        .font(CharkleTheme.text(.caption))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    // Condition 4: Media Kinds
                    ruleCard(title: "素材类型") {
                        CharkleFlowLayout(spacing: 7, lineSpacing: 7) {
                            ForEach(MediaKind.allCases, id: \.self) { kind in
                                let active = selectedKinds.contains(kind)
                                Button {
                                    if active { selectedKinds.remove(kind) } else { selectedKinds.insert(kind) }
                                } label: {
                                    Text(kind.localizedLabel)
                                        .font(CharkleTheme.text(.caption, weight: active ? .semibold : .regular))
                                        .foregroundStyle(active ? .white : .primary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 5)
                                        .background(
                                            active ? activeAccent : Color.primary.opacity(0.06),
                                            in: Capsule(style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // Condition 5: Minimum Rating
                    HStack(spacing: 10) {
                        fieldLabel("最低星级")
                        HStack(spacing: 4) {
                            ForEach(0...5, id: \.self) { star in
                                Button {
                                    minRating = star
                                } label: {
                                    Text(star == 0 ? "不限" : "\(star)★+")
                                        .font(CharkleTheme.text(.caption, weight: minRating == star ? .semibold : .regular))
                                        .foregroundStyle(minRating == star ? .white : .secondary)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(
                                            minRating == star ? activeAccent : Color.primary.opacity(0.06),
                                            in: Capsule(style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                if !draftRule.hasAnyCondition {
                    Text("请至少设置一项条件")
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(Color.orange)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.charkle(.standard, size: .sm))
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "创建" : "保存") {
                    let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "智能文件夹"
                        : name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let record = SmartFolderRecord(
                        id: existing?.id ?? UUID(),
                        name: finalName,
                        colorHex: selectedColorHexes.first,
                        rule: draftRule,
                        sortOrder: existing?.sortOrder ?? library.smartFolders.count,
                        createdAt: existing?.createdAt ?? Date(),
                        updatedAt: Date()
                    )
                    onSave(record)
                    dismiss()
                }
                .buttonStyle(.charkle(.accent, size: .sm))
                .keyboardShortcut(.defaultAction)
                .disabled(!draftRule.hasAnyCondition)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 560, height: 610)
        .background(CharkleTheme.surfaceElevated(for: colorScheme))
        .onAppear {
            cachedLiveMatchCount = liveMatchCount
        }
        .onChange(of: draftRule) { _, newRule in
            cachedLiveMatchCount = library.matchingCount(for: newRule)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(CharkleTheme.text(.caption, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func ruleCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(CharkleTheme.text(.body, weight: .semibold))
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous)
                .strokeBorder(CharkleTheme.hairline(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
        )
    }

    private func addCustomTag() {
        let tags = TagAutocomplete.commitTags(
            selecting: nil,
            rawInput: customTagInput,
            libraryTags: library.tagCounts
        )
        customTagInput = ""
        appendSelectedTags(tags)
    }

    private func appendSelectedTags(_ tags: [String]) {
        for tag in tags where !tag.isEmpty {
            if !selectedTags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                selectedTags.append(tag)
            }
        }
    }

    private func toggleColor(_ hex: String) {
        if let idx = selectedColorHexes.firstIndex(where: { $0.caseInsensitiveCompare(hex) == .orderedSame }) {
            selectedColorHexes.remove(at: idx)
        } else {
            selectedColorHexes.append(hex)
        }
    }
}

private extension Color {
    var charkleHexString: String? {
        guard let nsColor = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let r = Int((nsColor.redComponent * 255).rounded())
        let g = Int((nsColor.greenComponent * 255).rounded())
        let b = Int((nsColor.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}
