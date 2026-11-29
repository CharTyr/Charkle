import CharkleCore
import SwiftUI

/// Native iOS / iPadOS manual tag input with live autocomplete powered by `CharkleCore.TagAutocomplete`:
/// exact, prefix, substring, Mandarin full pinyin, pinyin initials, comma/space multi-tag support,
/// and recent/frequency ranking — matching desktop `CharkleTagAutocompleteField` 1:1.
struct MobileTagAutocompleteField: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @Binding var text: String
    let placeholder: String
    let libraryTags: [TagCount]
    let recentTagNames: [String]
    let tagUsageFrequency: [String: Int]
    let suggestedAssetTags: [String]
    let excludedTags: [String]
    let showRecentWhenEmpty: Bool
    let allowCreateNew: Bool
    let maxVisibleResults: Int
    var isInputFocused: Binding<Bool>? = nil
    let onCommitTags: ([String]) -> Void

    @FocusState private var localFocus: Bool

    init(
        placeholder: String = "添加标签…",
        text: Binding<String>,
        libraryTags: [TagCount],
        recentTagNames: [String] = [],
        tagUsageFrequency: [String: Int] = [:],
        suggestedAssetTags: [String] = [],
        excludedTags: [String] = [],
        showRecentWhenEmpty: Bool = true,
        allowCreateNew: Bool = true,
        maxVisibleResults: Int = 6,
        isInputFocused: Binding<Bool>? = nil,
        onCommitTags: @escaping ([String]) -> Void
    ) {
        self.placeholder = placeholder
        self._text = text
        self.libraryTags = libraryTags
        self.recentTagNames = recentTagNames
        self.tagUsageFrequency = tagUsageFrequency
        self.suggestedAssetTags = suggestedAssetTags
        self.excludedTags = excludedTags
        self.showRecentWhenEmpty = showRecentWhenEmpty
        self.allowCreateNew = allowCreateNew
        self.maxVisibleResults = maxVisibleResults
        self.isInputFocused = isInputFocused
        self.onCommitTags = onCommitTags
    }

    private var activeAccent: Color {
        MobileTheme.accent(for: colorScheme, source: accentSource)
    }

    private var autocompleteResult: TagAutocompleteResult? {
        guard localFocus else { return nil }
        let parsed = TagAutocomplete.parseInput(text)
        guard showRecentWhenEmpty || !parsed.activeToken.isEmpty else { return nil }
        return TagAutocomplete.suggest(
            input: text,
            libraryTags: libraryTags,
            recentTagNames: recentTagNames,
            tagUsageFrequency: tagUsageFrequency,
            suggestedAssetTags: suggestedAssetTags,
            excludedTags: excludedTags,
            allowCreateNew: allowCreateNew,
            limit: maxVisibleResults,
            emptyQueryLimit: min(6, maxVisibleResults)
        )
    }

    var body: some View {
        let fieldShape = RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
        let strokeWidth = MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency)
        let result = autocompleteResult

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "number")
                        .font(MobileTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(localFocus ? activeAccent : MobileTheme.tertiaryInk(for: colorScheme))

                    TextField(placeholder, text: $text)
                        .focused($localFocus)
                        .font(MobileTheme.text(.body))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit {
                            submitCurrentInput(result: result)
                        }

                    if !text.isEmpty {
                        Button {
                            text = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(MobileTheme.text(.caption))
                                .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空标签输入")
                    }
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .background(MobileTheme.inspectorFieldSurface(for: colorScheme), in: fieldShape)
                .overlay(
                    fieldShape.strokeBorder(
                        localFocus
                            ? activeAccent.opacity(colorScheme == .dark ? 0.65 : 0.55)
                            : MobileTheme.hairline(for: colorScheme),
                        lineWidth: localFocus ? 1.0 : strokeWidth
                    )
                )

                Button("添加") {
                    submitCurrentInput(result: result)
                }
                .buttonStyle(MobileButtonStyle(.accent, size: .sm))
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let result, (!result.options.isEmpty || result.alreadyAppliedExactMatch != nil) {
                suggestionTray(result)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion), value: localFocus)
        .onChange(of: localFocus) { _, focused in
            isInputFocused?.wrappedValue = focused
        }
    }

    @ViewBuilder
    private func suggestionTray(_ result: TagAutocompleteResult) -> some View {
        let trayShape = RoundedRectangle(cornerRadius: MobileTheme.Radius.popoverInner, style: .continuous)
        let strokeWidth = MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency)

        VStack(alignment: .leading, spacing: 0) {
            if result.isEmptyQuery, !result.options.isEmpty {
                Text("最近与常用标签")
                    .font(MobileTheme.text(.caption, weight: .medium))
                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
            }

            if let already = result.alreadyAppliedExactMatch, result.options.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(MobileTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                    Text("已添加标签「\(already)」")
                        .font(MobileTheme.text(.body))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
            }

            ForEach(Array(result.options.enumerated()), id: \.element.id) { idx, option in
                Button {
                    applyOption(option)
                } label: {
                    optionRow(option)
                }
                .buttonStyle(.plain)

                if idx < result.options.count - 1 {
                    Rectangle()
                        .fill(MobileTheme.hairline(for: colorScheme))
                        .frame(height: strokeWidth)
                        .padding(.leading, 10)
                }
            }
        }
        .padding(.vertical, 4)
        .background(MobileTheme.surfaceElevated(for: colorScheme), in: trayShape)
        .overlay(trayShape.strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: strokeWidth))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.24 : 0.06), radius: 8, y: 3)
    }

    @ViewBuilder
    private func optionRow(_ option: TagAutocompleteOption) -> some View {
        switch option.kind {
        case .existing(let count, let isAISuggested):
            HStack(spacing: 8) {
                Image(systemName: "number")
                    .font(MobileTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(
                        isAISuggested
                            ? activeAccent
                            : MobileTheme.tertiaryInk(for: colorScheme)
                    )

                Text(option.name)
                    .font(MobileTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if isAISuggested {
                    Text("推荐")
                        .font(MobileTheme.text(.caption, weight: .medium))
                        .foregroundStyle(activeAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(MobileTheme.accentSoft(for: colorScheme, source: accentSource), in: Capsule())
                }

                Spacer(minLength: 4)

                if count > 0 {
                    Text("\(count)")
                        .font(MobileTheme.text(.caption).monospacedDigit())
                        .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .contentShape(Rectangle())

        case .createNew:
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .font(MobileTheme.text(.body, weight: .semibold))
                    .foregroundStyle(activeAccent)
                Text("创建新标签「\(option.name)」")
                    .font(MobileTheme.text(.body, weight: .medium))
                    .foregroundStyle(activeAccent)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
    }

    private func applyOption(_ option: TagAutocompleteOption) {
        MobileHaptics.selection()
        let committed = TagAutocomplete.commitTags(
            selecting: option,
            rawInput: text,
            libraryTags: libraryTags
        )
        text = ""
        guard !committed.isEmpty else { return }
        onCommitTags(committed)
    }

    private func submitCurrentInput(result: TagAutocompleteResult?) {
        let exactOption: TagAutocompleteOption? = result?.options.first(where: { option in
            if case .existing = option.kind {
                return option.name.compare(
                    result?.activeToken ?? "",
                    options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
                ) == .orderedSame
            }
            return false
        })
        let committed = TagAutocomplete.commitTags(
            selecting: exactOption,
            rawInput: text,
            libraryTags: libraryTags
        )
        text = ""
        guard !committed.isEmpty else { return }
        onCommitTags(committed)
    }
}
