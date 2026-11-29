import AppKit
import CharkleCore
import SwiftUI

private nonisolated struct TagSuggestionQuery: Equatable, Sendable {
    let text: String
    let libraryTags: [TagCount]
    let recentTagNames: [String]
    let tagUsageFrequency: [String: Int]
    let suggestedAssetTags: [String]
    let excludedTags: [String]
    let allowCreateNew: Bool
    let limit: Int

    @concurrent
    func evaluate() async -> TagAutocompleteResult {
        TagAutocomplete.suggest(
            input: text, libraryTags: libraryTags, recentTagNames: recentTagNames,
            tagUsageFrequency: tagUsageFrequency, suggestedAssetTags: suggestedAssetTags,
            excludedTags: excludedTags, allowCreateNew: allowCreateNew, limit: limit,
            emptyQueryLimit: min(6, limit)
        )
    }
}

/// Native macOS manual tag input with live autocomplete (exact, prefix, substring, Mandarin full pinyin,
/// pinyin initials, comma-separated multi-tag support, and recent/frequency ranking).
///
/// Renders an inline attached suggestion tray directly beneath the field so it never clips inside
/// `ScrollView`s or `.popover`s, never steals `NSTextField` focus, and respects Chinese IME composition
/// (`NSTextInputClient.hasMarkedText()`).
public struct CharkleTagAutocompleteField<ResetID: Equatable>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @Binding private var text: String
    private let placeholder: String
    private let libraryTags: [TagCount]
    private let recentTagNames: [String]
    private let tagUsageFrequency: [String: Int]
    private let suggestedAssetTags: [String]
    private let excludedTags: [String]
    private let showRecentWhenEmpty: Bool
    private let allowCreateNew: Bool
    private let autoFocus: Bool
    private let keepFocusAfterCommit: Bool
    private let maxVisibleResults: Int
    private let resetID: ResetID
    private let onCommitTags: ([String]) -> Void

    @FocusState private var isFocused: Bool
    @State private var highlightedIndex: Int = 0
    @State private var isDismissedByEscape: Bool = false
    @State private var hasNavigatedWhileEmpty: Bool = false

    public init(
        placeholder: String = "添加标签…",
        text: Binding<String>,
        libraryTags: [TagCount],
        recentTagNames: [String] = [],
        tagUsageFrequency: [String: Int] = [:],
        suggestedAssetTags: [String] = [],
        excludedTags: [String] = [],
        showRecentWhenEmpty: Bool = true,
        allowCreateNew: Bool = true,
        autoFocus: Bool = false,
        keepFocusAfterCommit: Bool = true,
        maxVisibleResults: Int = 8,
        resetID: ResetID,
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
        self.autoFocus = autoFocus
        self.keepFocusAfterCommit = keepFocusAfterCommit
        self.maxVisibleResults = maxVisibleResults
        self.resetID = resetID
        self.onCommitTags = onCommitTags
    }

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    @State private var suggestions: (query: TagSuggestionQuery, result: TagAutocompleteResult)?

    private var suggestionQuery: TagSuggestionQuery? {
        guard isFocused, !isDismissedByEscape,
              showRecentWhenEmpty || !TagAutocomplete.parseInput(text).activeToken.isEmpty else { return nil }
        return TagSuggestionQuery(
            text: text, libraryTags: libraryTags, recentTagNames: recentTagNames,
            tagUsageFrequency: tagUsageFrequency, suggestedAssetTags: suggestedAssetTags,
            excludedTags: excludedTags, allowCreateNew: allowCreateNew, limit: maxVisibleResults
        )
    }

    public var body: some View {
        let fieldShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
        let query = suggestionQuery
        let result = suggestions.flatMap { cached in
            cached.query == query ? cached.result : nil
        }

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "number")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isFocused ? activeAccent : Color.secondary.opacity(0.65))

                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(CharkleTheme.text(.caption))
                    .focused($isFocused)
                    .onSubmit {
                        handleSubmit(currentResult: result)
                    }

                if !text.isEmpty {
                    Button {
                        text = ""
                        isDismissedByEscape = false
                        highlightedIndex = 0
                        hasNavigatedWhileEmpty = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空输入")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(CharkleTheme.inspectorFieldSurface(for: colorScheme), in: fieldShape)
            .overlay {
                fieldShape.strokeBorder(
                    isFocused
                        ? activeAccent.opacity(colorScheme == .dark ? 0.65 : 0.55)
                        : CharkleTheme.hairline(for: colorScheme),
                    lineWidth: isFocused ? 1.0 : (reduceTransparency ? 1.0 : CharkleTheme.hairlineWidth)
                )
            }
            .onKeyPress(.downArrow) {
                handleArrowMove(delta: 1, currentResult: result)
            }
            .onKeyPress(.upArrow) {
                handleArrowMove(delta: -1, currentResult: result)
            }
            .onKeyPress(.tab) {
                handleTabComplete(currentResult: result)
            }
            .onKeyPress(.escape) {
                handleEscape(hasDropdown: result != nil)
            }

            if let result {
                suggestionTray(result: result)
                    .transition(CharkleMotion.revealTransition(offsetY: -4, reduced: reduceMotion))
            }
        }
        .background {
            if isFocused {
                CharkleTagAutocompleteEventBridge(
                    onClickOutside: { shouldResignResponder, hostWindow in
                        dismissAndUnfocus(
                            resignResponder: shouldResignResponder,
                            in: hostWindow
                        )
                    },
                    onWindowResignKey: {
                        isDismissedByEscape = true
                        hasNavigatedWhileEmpty = false
                    },
                    onKeyDown: { event, hostWindow in
                        handleBridgeKeyDown(
                            event,
                            in: hostWindow,
                            currentResult: result
                        )
                    }
                )
                .allowsHitTesting(false)
            }
        }
        .animation(
            CharkleMotion.enterExit(
                result != nil,
                enter: CharkleMotion.popoverEnter,
                exit: CharkleMotion.popoverExit,
                reduced: reduceMotion
            ),
            value: result != nil
        )
        .onAppear {
            if autoFocus {
                DispatchQueue.main.async {
                    isFocused = true
                }
            }
        }
        .task(id: query) {
            guard let query else {
                suggestions = nil
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(40))
                let result = await query.evaluate()
                try Task.checkCancellation()
                suggestions = result.options.isEmpty && result.alreadyAppliedExactMatch == nil ? nil : (query, result)
            } catch {
                // SwiftUI cancels the task when the input or its context changes.
            }
        }
        .onChange(of: text) { _, newValue in
            isDismissedByEscape = false
            highlightedIndex = 0
            if !TagAutocomplete.parseInput(newValue).activeToken.isEmpty {
                hasNavigatedWhileEmpty = false
            }
        }
        .onChange(of: isFocused) { _, focused in
            if focused {
                isDismissedByEscape = false
                highlightedIndex = 0
                hasNavigatedWhileEmpty = false
            } else {
                isDismissedByEscape = false
                hasNavigatedWhileEmpty = false
            }
        }
        .onChange(of: resetID) { _, _ in
            isDismissedByEscape = false
            highlightedIndex = 0
            hasNavigatedWhileEmpty = false
        }
    }

    // MARK: - Suggestion Tray

    @ViewBuilder
    private func suggestionTray(result: TagAutocompleteResult) -> some View {
        let trayOuterRadius: CGFloat = CharkleTheme.Radius.chip + 2
        let trayShape = RoundedRectangle(cornerRadius: trayOuterRadius, style: .continuous)
        let innerRadius = CharkleTheme.Radius.concentricInner(outer: trayOuterRadius, padding: 4)
        let activeHighlightIndex: Int? = {
            guard !result.options.isEmpty else { return nil }
            if result.isEmptyQuery && !hasNavigatedWhileEmpty {
                return nil
            }
            return min(max(0, highlightedIndex), result.options.count - 1)
        }()

        VStack(alignment: .leading, spacing: 2) {
            if result.isEmptyQuery && !result.options.isEmpty {
                Text("最近与常用标签")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme).opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .padding(.bottom, 1)
            }

            if let applied = result.alreadyAppliedExactMatch {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CharkleTheme.positive(for: colorScheme))
                    Text("#\(applied) 已添加")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }

            if !result.options.isEmpty {
                let hasCreateDivider = result.options.count > 1 && result.options.contains {
                    if case .createNew = $0.kind { return true }
                    return false
                }
                let naturalListHeight = CGFloat(result.options.count) * 26
                    + CGFloat(max(0, result.options.count - 1)) * 2
                    + (hasCreateDivider ? 5 : 0)
                    + 8
                let listHeight = min(204, naturalListHeight)

                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(result.options.enumerated()), id: \.element.id) { index, option in
                                let isSelected = activeHighlightIndex == index
                                if case .createNew = option.kind, index > 0 {
                                    CharkleHairlineDivider()
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                }

                                Button {
                                    commit(selecting: option)
                                } label: {
                                    suggestionRow(
                                        option: option,
                                        activeToken: result.activeToken,
                                        isSelected: isSelected,
                                        cornerRadius: innerRadius
                                    )
                                }
                                .buttonStyle(.plain)
                                .id(option.id)
                                .onHover { hovering in
                                    if hovering {
                                        highlightedIndex = index
                                        if result.isEmptyQuery {
                                            hasNavigatedWhileEmpty = true
                                        }
                                    }
                                }
                            }
                        }
                        .padding(4)
                    }
                    .charkleCleanScrollbars(hidden: false)
                    .frame(height: listHeight)
                    .onChange(of: highlightedIndex) { _, nextIdx in
                        guard result.options.indices.contains(nextIdx) else { return }
                        let targetID = result.options[nextIdx].id
                        withAnimation(CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion)) {
                            proxy.scrollTo(targetID, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(CharkleTheme.surfaceElevated(for: colorScheme), in: trayShape)
        .overlay {
            trayShape.strokeBorder(
                CharkleTheme.hairline(for: colorScheme),
                lineWidth: reduceTransparency ? 1.0 : CharkleTheme.hairlineWidth
            )
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08),
            radius: 8,
            x: 0,
            y: 3
        )
    }

    @ViewBuilder
    private func suggestionRow(
        option: TagAutocompleteOption,
        activeToken: String,
        isSelected: Bool,
        cornerRadius: CGFloat
    ) -> some View {
        let rowShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let rowFill = isSelected
            ? activeAccent.opacity(colorScheme == .dark ? 0.22 : 0.12)
            : Color.clear

        HStack(spacing: 6) {
            switch option.kind {
            case .existing(let count, let isAISuggested):
                Image(systemName: isAISuggested ? "sparkles" : "number")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isAISuggested || isSelected ? activeAccent : Color.secondary.opacity(0.75))
                    .frame(width: 12, alignment: .center)

                highlightedTagText(name: option.name, activeToken: activeToken)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if count > 0 {
                    Text("\(count)")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme).opacity(0.8))
                } else if isAISuggested {
                    Text("建议")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(activeAccent)
                }

                if isSelected {
                    Text("↵")
                        .font(CharkleTheme.text(.caption, weight: .medium, design: .monospaced))
                        .foregroundStyle(activeAccent.opacity(0.85))
                }

            case .createNew:
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(activeAccent)
                    .frame(width: 12, alignment: .center)

                Text("创建「\(option.name)」")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if isSelected {
                    Text("↵")
                        .font(CharkleTheme.text(.caption, weight: .medium, design: .monospaced))
                        .foregroundStyle(activeAccent.opacity(0.85))
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(rowFill, in: rowShape)
        .contentShape(Rectangle())
    }

    private func highlightedTagText(name: String, activeToken: String) -> Text {
        var attributed = AttributedString(name)
        attributed.font = CharkleTheme.text(.caption, weight: .medium)
        attributed.foregroundColor = .primary

        if !activeToken.isEmpty,
           let range = TagAutocomplete.matchedRange(in: name, for: activeToken),
           let lower = AttributedString.Index(range.lowerBound, within: attributed),
           let upper = AttributedString.Index(range.upperBound, within: attributed) {
            attributed[lower..<upper].foregroundColor = activeAccent
            attributed[lower..<upper].font = CharkleTheme.text(.caption, weight: .semibold)
        }
        return Text(attributed)
    }

    // MARK: - Keyboard & Commit Handling

    private static func hasActiveMarkedText(in window: NSWindow? = NSApp.keyWindow) -> Bool {
        guard let textInput = window?.firstResponder as? any NSTextInputClient else {
            return false
        }
        return textInput.hasMarkedText()
    }

    private func dismissAndUnfocus(resignResponder: Bool, in hostWindow: NSWindow?) {
        isDismissedByEscape = true
        hasNavigatedWhileEmpty = false
        isFocused = false
        if resignResponder {
            DispatchQueue.main.async {
                guard let win = hostWindow ?? NSApp.keyWindow else { return }
                if win.firstResponder is NSTextView || win.firstResponder is NSTextField || win.firstResponder is NSText {
                    win.makeFirstResponder(nil)
                }
            }
        }
    }

    private func handleBridgeKeyDown(
        _ event: NSEvent,
        in hostWindow: NSWindow,
        currentResult: TagAutocompleteResult?
    ) -> NSEvent? {
        guard isFocused, !Self.hasActiveMarkedText(in: hostWindow) else {
            return event
        }
        let primaryModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard primaryModifiers.isEmpty else {
            return event
        }

        switch event.keyCode {
        case 53: // Escape
            if currentResult != nil {
                isDismissedByEscape = true
                hasNavigatedWhileEmpty = false
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    isFocused = false
                    hostWindow.makeFirstResponder(nil)
                }
                return nil
            } else {
                isFocused = false
                hostWindow.makeFirstResponder(nil)
                return nil
            }
        case 125: // Down arrow
            if handleArrowMove(delta: 1, currentResult: currentResult) == .handled {
                return nil
            }
            return event
        case 126: // Up arrow
            if handleArrowMove(delta: -1, currentResult: currentResult) == .handled {
                return nil
            }
            return event
        case 48: // Tab
            if handleTabComplete(currentResult: currentResult) == .handled {
                return nil
            }
            return event
        default:
            return event
        }
    }

    private func handleArrowMove(delta: Int, currentResult: TagAutocompleteResult?) -> KeyPress.Result {
        guard isFocused,
              !Self.hasActiveMarkedText(),
              let result = currentResult,
              !result.options.isEmpty else {
            return .ignored
        }
        let count = result.options.count
        if result.isEmptyQuery && !hasNavigatedWhileEmpty {
            highlightedIndex = delta > 0 ? 0 : (count - 1)
            hasNavigatedWhileEmpty = true
        } else {
            highlightedIndex = (highlightedIndex + delta + count) % count
        }
        return .handled
    }

    private func handleTabComplete(currentResult: TagAutocompleteResult?) -> KeyPress.Result {
        guard isFocused,
              !Self.hasActiveMarkedText(),
              let result = currentResult,
              !result.options.isEmpty else {
            return .ignored
        }
        let idx = min(max(0, highlightedIndex), result.options.count - 1)
        let option = result.options[idx]
        guard case .existing = option.kind else {
            return .ignored
        }
        text = TagAutocomplete.tabCompletedInput(selecting: option, rawInput: text)
        highlightedIndex = 0
        hasNavigatedWhileEmpty = false
        return .handled
    }

    private func handleEscape(hasDropdown: Bool) -> KeyPress.Result {
        guard isFocused, !Self.hasActiveMarkedText() else {
            return .ignored
        }
        guard hasDropdown else {
            return .ignored
        }
        isDismissedByEscape = true
        hasNavigatedWhileEmpty = false
        return .handled
    }

    private func handleSubmit(currentResult: TagAutocompleteResult?) {
        guard !Self.hasActiveMarkedText() else { return }
        if let result = currentResult, !result.options.isEmpty {
            let canPickHighlighted = !result.isEmptyQuery || hasNavigatedWhileEmpty
            if canPickHighlighted {
                let idx = min(max(0, highlightedIndex), result.options.count - 1)
                commit(selecting: result.options[idx])
                return
            }
        }
        let fallbackTags = TagAutocomplete.commitTags(
            selecting: nil,
            rawInput: text,
            libraryTags: libraryTags
        )
        guard !fallbackTags.isEmpty else { return }
        text = ""
        highlightedIndex = 0
        hasNavigatedWhileEmpty = false
        isDismissedByEscape = false
        onCommitTags(fallbackTags)
        if keepFocusAfterCommit {
            DispatchQueue.main.async {
                isFocused = true
            }
        }
    }

    private func commit(selecting option: TagAutocompleteOption) {
        let tagsToCommit = TagAutocomplete.commitTags(
            selecting: option,
            rawInput: text,
            libraryTags: libraryTags
        )
        text = ""
        highlightedIndex = 0
        hasNavigatedWhileEmpty = false
        isDismissedByEscape = false
        guard !tagsToCommit.isEmpty else { return }
        onCommitTags(tagsToCommit)
        if keepFocusAfterCommit {
            DispatchQueue.main.async {
                isFocused = true
            }
        }
    }
}

public extension CharkleTagAutocompleteField where ResetID == Int {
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
        autoFocus: Bool = false,
        keepFocusAfterCommit: Bool = true,
        maxVisibleResults: Int = 8,
        onCommitTags: @escaping ([String]) -> Void
    ) {
        self.init(
            placeholder: placeholder,
            text: text,
            libraryTags: libraryTags,
            recentTagNames: recentTagNames,
            tagUsageFrequency: tagUsageFrequency,
            suggestedAssetTags: suggestedAssetTags,
            excludedTags: excludedTags,
            showRecentWhenEmpty: showRecentWhenEmpty,
            allowCreateNew: allowCreateNew,
            autoFocus: autoFocus,
            keepFocusAfterCommit: keepFocusAfterCommit,
            maxVisibleResults: maxVisibleResults,
            resetID: 0,
            onCommitTags: onCommitTags
        )
    }
}

// MARK: - Focus-Scoped AppKit Event Bridge (Click-Outside Dismissal + Field-Editor Key Handling)

/// Lightweight AppKit event bridge mounted *only* while `CharkleTagAutocompleteField` is focused
/// (`0.0%` idle cost when unfocused). Detects clicks outside the input + suggestion tray so macOS
/// `NSTextField` cleanly resigns focus and collapses the tray, and intercepts `Esc` / `↑` / `↓` / `Tab`
/// before AppKit's field editor swallows them.
private struct CharkleTagAutocompleteEventBridge: NSViewRepresentable {
    let onClickOutside: @MainActor (Bool, NSWindow?) -> Void
    let onWindowResignKey: @MainActor () -> Void
    let onKeyDown: @MainActor (NSEvent, NSWindow) -> NSEvent?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onClickOutside: onClickOutside,
            onWindowResignKey: onWindowResignKey,
            onKeyDown: onKeyDown
        )
    }

    func makeNSView(context: Context) -> AnchorNSView {
        let view = AnchorNSView()
        view.coordinator = context.coordinator
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: AnchorNSView, context: Context) {
        context.coordinator.onClickOutside = onClickOutside
        context.coordinator.onWindowResignKey = onWindowResignKey
        context.coordinator.onKeyDown = onKeyDown
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: AnchorNSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    final class AnchorNSView: NSView {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                coordinator?.attach(to: self)
            } else {
                coordinator?.teardown()
            }
        }
    }

    @MainActor
    final class Coordinator {
        var onClickOutside: @MainActor (Bool, NSWindow?) -> Void
        var onWindowResignKey: @MainActor () -> Void
        var onKeyDown: @MainActor (NSEvent, NSWindow) -> NSEvent?

        private weak var anchorView: NSView?
        private var eventMonitor: Any?
        private var resignObserver: NSObjectProtocol?

        init(
            onClickOutside: @escaping @MainActor (Bool, NSWindow?) -> Void,
            onWindowResignKey: @escaping @MainActor () -> Void,
            onKeyDown: @escaping @MainActor (NSEvent, NSWindow) -> NSEvent?
        ) {
            self.onClickOutside = onClickOutside
            self.onWindowResignKey = onWindowResignKey
            self.onKeyDown = onKeyDown
        }

        func attach(to view: NSView) {
            anchorView = view

            if eventMonitor == nil {
                eventMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .rightMouseDown, .keyDown]
                ) { [weak self] event in
                    guard let self, let anchor = self.anchorView, let hostWindow = anchor.window else {
                        return event
                    }
                    if event.type == .leftMouseDown || event.type == .rightMouseDown {
                        if event.window !== hostWindow {
                            self.onClickOutside(true, hostWindow)
                            return event
                        }
                        let pointInAnchor = anchor.convert(event.locationInWindow, from: nil)
                        if !anchor.bounds.contains(pointInAnchor) {
                            let hit = hostWindow.contentView?.hitTest(event.locationInWindow)
                            let clickedAnotherTextControl = (hit is NSTextView) || (hit is NSTextField) || (hit is NSText)
                            self.onClickOutside(!clickedAnotherTextControl, hostWindow)
                        }
                        return event
                    }
                    if event.type == .keyDown, event.window === hostWindow {
                        return self.onKeyDown(event, hostWindow)
                    }
                    return event
                }
            }

            if resignObserver == nil, let hostWindow = view.window {
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: hostWindow,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.onWindowResignKey()
                    }
                }
            }
        }

        func teardown() {
            if let monitor = eventMonitor {
                NSEvent.removeMonitor(monitor)
                eventMonitor = nil
            }
            if let observer = resignObserver {
                NotificationCenter.default.removeObserver(observer)
                resignObserver = nil
            }
        }

        isolated deinit {
            teardown()
        }
    }
}
