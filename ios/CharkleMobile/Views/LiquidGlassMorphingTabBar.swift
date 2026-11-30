import CharkleCore
import SwiftUI

enum MobilePrimaryTab: Int, CaseIterable, Hashable, Sendable {
    case library = 0
    case inbox = 1
    case moodboards = 2

    var title: String {
        switch self {
        case .library: "素材库"
        case .inbox: "收件箱"
        case .moodboards: "情绪板"
        }
    }

    var icon: String {
        switch self {
        case .library: "square.grid.2x2"
        case .inbox: "tray"
        case .moodboards: "rectangle.3.group"
        }
    }

    var activeIcon: String {
        switch self {
        case .library: "square.grid.2x2.fill"
        case .inbox: "tray.fill"
        case .moodboards: "rectangle.3.group.fill"
        }
    }
}

enum MobileSearchScopeMode: String, CaseIterable, Identifiable, Sendable {
    case all
    case color
    case currentFolder
    case pinterest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部素材"
        case .color: "按主色调搜图"
        case .currentFolder: "仅当前文件夹"
        case .pinterest: "Pinterest 空间"
        }
    }

    var placeholder: String {
        switch self {
        case .all: "搜索素材或画面描述…"
        case .color: "关键词或点上方色板…"
        case .currentFolder: "在当前目录中搜图…"
        case .pinterest: "探索 Pinterest 灵感…"
        }
    }

    var symbol: String {
        switch self {
        case .all: "magnifyingglass"
        case .color: "paintpalette.fill"
        case .currentFolder: "folder.fill"
        case .pinterest: "sparkles"
        }
    }

    func accentColor(for scheme: ColorScheme) -> Color {
        switch self {
        case .all: MobileTheme.accent(for: scheme)
        case .color: MobileTheme.warning(for: scheme)
        case .currentFolder: MobileTheme.positive(for: scheme)
        case .pinterest: MobileTheme.destructive(for: scheme)
        }
    }
}

private struct CharkleMorphGlassIDModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffectID(id, in: namespace)
        } else {
            content.matchedGeometryEffect(id: id, in: namespace)
        }
    }
}

private extension View {
    func charkleMorphGlassID(_ id: String, in namespace: Namespace.ID) -> some View {
        modifier(CharkleMorphGlassIDModifier(id: id, namespace: namespace))
    }
}

/// Liquid Glass Morphing Bottom Bar for iPhone (Scheme A):
/// - Default state: Left 3-tab Liquid Glass capsule (`素材库` / `收件箱` / `情绪板`) with real-time
///   horizontal drag-scrubbing refracting lens + swipe-up/re-tap on `素材库` to open Directory & Filters;
///   Right compact companion capsule (`⚙️` 1-tap Settings with live sync status dot + `🔍` Liquid Search).
/// - Scroll-minimized state: Scrolling down collapses the left 3-tab capsule into a compact circular
///   active-tab button tucked into the bottom-left corner and collapses the right capsule into a compact
///   circular search button tucked into the bottom-right corner; tapping expands back to normal size.
/// - Expanded search state: Tapping `🔍` morphs the 3-tab bar into a circular return button, detaches `⚙️`
///   into its own circle, and stretches `🔍` into a full thumb-reachable bottom Liquid Search input bar with
///   a direct contextual submit / keyboard-dismiss action button (zero redundant scope submenu).
struct LiquidGlassMorphingTabBar: View {
    @Bindable var store: MobileAppStore
    @Bindable var dockMinimizeController: MobileDockMinimizeController
    @Binding var activeTab: CompactTab
    @Binding var lastPrimaryTab: MobilePrimaryTab
    @Binding var isSearchExpanded: Bool
    @Binding var searchScopeMode: MobileSearchScopeMode

    let onOpenDirectoryAndFilters: () -> Void
    let onSelectSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @Namespace private var morphNamespace
    @FocusState private var isSearchFieldFocused: Bool

    // Horizontal drag-scrubbing refracting lens state
    @State private var isScrubbing: Bool = false
    @State private var scrubCenterX: CGFloat = 0
    @State private var scrubHoverTab: MobilePrimaryTab? = nil
    @State private var dragStartTab: MobilePrimaryTab? = nil
    @State private var didTriggerLibrarySwipeUp: Bool = false
    @State private var expandedPrimaryWidth: CGFloat = 244
    @State private var expandedSearchWidth: CGFloat = 224

    private var morphAnimation: Animation? {
        reduceMotion
            ? nil
            : .spring(response: 0.38, dampingFraction: 0.82)
    }

    private var syncStatusDotColor: Color {
        if case .error = store.syncStatus.phase {
            return MobileTheme.destructive(for: colorScheme)
        }
        if store.isSyncing || store.syncStatus.isSyncing {
            return MobileTheme.accent(for: colorScheme)
        }
        return store.hasConnectedCloudBackend
            ? MobileTheme.positive(for: colorScheme)
            : MobileTheme.warning(for: colorScheme)
    }

    private var activePrimaryTab: MobilePrimaryTab? {
        switch activeTab {
        case .library: .library
        case .inbox: .inbox
        case .moodboards: .moodboards
        case .search, .settings: nil
        }
    }

    private var minimizedLeftSymbol: String {
        switch activeTab {
        case .library: MobilePrimaryTab.library.activeIcon
        case .inbox: MobilePrimaryTab.inbox.activeIcon
        case .moodboards: MobilePrimaryTab.moodboards.activeIcon
        case .settings: "gearshape.fill"
        case .search: lastPrimaryTab.activeIcon
        }
    }

    var body: some View {
        let isMinimized = dockMinimizeController.isMinimized

        CharkleGlassCluster(spacing: 8) {
            if !isSearchExpanded {
                HStack(spacing: 8) {
                    morphingPrimaryTabCapsule(isMinimized: isMinimized)
                        .charkleMorphGlassID("primaryTabs", in: morphNamespace)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    morphingRightCompanionCapsule(isMinimized: isMinimized)
                        .charkleMorphGlassID("companionDock", in: morphNamespace)
                }
            } else {
                HStack(spacing: isMinimized ? 0 : 8) {
                    collapsedReturnCircle(isMinimized: isMinimized)
                        .charkleMorphGlassID("primaryTabs", in: morphNamespace)

                    detachedSettingsCircle
                        .charkleMorphGlassID("settingsSlot", in: morphNamespace)
                        .frame(width: isMinimized ? 0 : 56, height: isMinimized ? 48 : 56)
                        .opacity(isMinimized ? 0 : 1)
                        .scaleEffect(isMinimized && !reduceMotion ? 0.45 : 1.0)
                        .allowsHitTesting(!isMinimized)
                        .accessibilityHidden(isMinimized)
                        .clipped()

                    morphingExpandedSearchCapsule(isMinimized: isMinimized)
                        .charkleMorphGlassID("companionDock", in: morphNamespace)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, isMinimized ? 16 : 14)
        .padding(.bottom, isMinimized ? 6 : 8)
        .animation(morphAnimation, value: isSearchExpanded)
        .animation(morphAnimation, value: isMinimized)
        .onChange(of: isMinimized) { _, minimized in
            if minimized {
                isScrubbing = false
                scrubHoverTab = nil
                dragStartTab = nil
            }
        }
        .onChange(of: isSearchExpanded) { _, expanded in
            if !expanded {
                isSearchFieldFocused = false
                MobileKeyboard.dismiss()
            }
        }
    }

    // MARK: - Scroll-Minimized Corner Controls (Continuous Single-Identity Liquid Glass Morph)

    private var minimizedLeftCornerCircle: some View {
        Button {
            MobileHaptics.light()
            dockMinimizeController.expand()
        } label: {
            Image(systemName: minimizedLeftSymbol)
                .font(.system(size: 17.5, weight: .semibold))
                .foregroundStyle(MobileTheme.accent(for: colorScheme, source: store.accentSource))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(MobileTactileButtonStyle())
        .accessibilityLabel("展开导航栏")
    }

    private var minimizedRightSearchCircle: some View {
        Button {
            MobileHaptics.light()
            if isSearchExpanded {
                dockMinimizeController.expand()
            } else {
                enterSearchFromDock()
            }
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(MobileTheme.accent(for: colorScheme, source: store.accentSource))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(MobileTactileButtonStyle())
        .accessibilityLabel(isSearchExpanded ? "展开搜索栏" : "打开搜图")
    }

    private func enterSearchFromDock() {
        let focusToken = MobileKeyboard.dismissSequence
        withAnimation(morphAnimation) {
            dockMinimizeController.expand()
            isSearchExpanded = true
            activeTab = .search
        }
        if searchScopeMode != .pinterest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                if isSearchExpanded && !dockMinimizeController.isMinimized && MobileKeyboard.dismissSequence == focusToken {
                    isSearchFieldFocused = true
                }
            }
        }
    }

    // MARK: - Default Left 3-Tab Capsule with Interactive Scrubbing Lens

    private func morphingPrimaryTabCapsule(isMinimized: Bool) -> some View {
        Color.clear
            .frame(maxWidth: isMinimized ? 48 : .infinity)
            .frame(height: isMinimized ? 48 : 60)
            .onGeometryChange(for: CGFloat.self) { proxy in
                floor(proxy.size.width)
            } action: { _, width in
                if !isMinimized && width > 120 && abs(width - expandedPrimaryWidth) >= 2 {
                    expandedPrimaryWidth = width
                }
            }
            .overlay(alignment: .leading) {
                primaryTabCapsule
                    .frame(
                        width: isMinimized ? expandedPrimaryWidth : nil,
                        height: 60
                    )
                    .frame(maxWidth: isMinimized ? nil : .infinity)
                    .opacity(isMinimized ? 0 : 1)
                    .scaleEffect(isMinimized && !reduceMotion ? 0.84 : 1.0, anchor: .leading)
                    .allowsHitTesting(!isMinimized)
                    .accessibilityHidden(isMinimized)
            }
            .overlay {
                minimizedLeftCornerCircle
                    .opacity(isMinimized ? 1 : 0)
                    .scaleEffect(isMinimized || reduceMotion ? 1.0 : 0.68)
                    .allowsHitTesting(isMinimized)
                    .accessibilityHidden(!isMinimized)
            }
            .clipShape(Capsule())
            .charkleFloatingCapsule(interactive: true)
    }

    private var primaryTabCapsule: some View {
        GeometryReader { proxy in
            let inset: CGFloat = 4
            let innerWidth = max(60, proxy.size.width - inset * 2)
            let slotWidth = innerWidth / CGFloat(MobilePrimaryTab.allCases.count)
            let highlightedTab = isScrubbing ? scrubHoverTab : activePrimaryTab
            let targetIndex = highlightedTab?.rawValue
            let restingX: CGFloat = {
                guard let idx = targetIndex else { return inset }
                return inset + CGFloat(idx) * slotWidth
            }()
            let liveLensX: CGFloat = {
                if isScrubbing {
                    let clamped = max(inset, min(proxy.size.width - inset - slotWidth, scrubCenterX - slotWidth / 2))
                    return clamped
                }
                return restingX
            }()

            ZStack(alignment: .leading) {
                // Sliding & scrubbing Liquid Glass refracting lens
                if highlightedTab != nil {
                    scrubbingLensView
                        .frame(width: slotWidth, height: proxy.size.height - inset * 2)
                        .offset(x: liveLensX)
                        .animation(
                            isScrubbing
                                ? .interactiveSpring(response: 0.16, dampingFraction: 0.86)
                                : MobileMotion.accessible(MobileMotion.gestureSpring, reduced: reduceMotion),
                            value: liveLensX
                        )
                        .animation(
                            MobileMotion.accessible(.spring(response: 0.24, dampingFraction: 0.78), reduced: reduceMotion),
                            value: isScrubbing
                        )
                }

                HStack(spacing: 0) {
                    ForEach(MobilePrimaryTab.allCases, id: \.self) { tab in
                        let isHighlighted = highlightedTab == tab
                        VStack(spacing: 3) {
                            Image(systemName: isHighlighted ? tab.activeIcon : tab.icon)
                                .font(.system(size: 18, weight: .semibold))
                                .frame(height: 20)
                            Text(tab.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(isHighlighted ? MobileTheme.accent(for: colorScheme, source: store.accentSource) : .primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
                        .accessibilityLabel(tab.title)
                        .accessibilityAction {
                            activatePrimaryTab(tab)
                        }
                    }
                }
                .padding(.horizontal, inset)
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let loc = value.location
                        let startIdx = tabIndex(at: value.startLocation.x, totalWidth: proxy.size.width, inset: inset)
                        if dragStartTab == nil {
                            dragStartTab = MobilePrimaryTab(rawValue: startIdx)
                            didTriggerLibrarySwipeUp = false
                        }

                        let dx = value.translation.width
                        let dy = value.translation.height

                        // Swipe up on Library slot -> open Directory & Filters sheet
                        if dragStartTab == .library,
                           !isScrubbing,
                           !didTriggerLibrarySwipeUp,
                           dy <= -18,
                           abs(dy) > abs(dx) * 1.25 {
                            didTriggerLibrarySwipeUp = true
                            MobileHaptics.light()
                            onOpenDirectoryAndFilters()
                            return
                        }

                        if !didTriggerLibrarySwipeUp, !isScrubbing, abs(dx) > 6 {
                            isScrubbing = true
                            scrubCenterX = loc.x
                            scrubHoverTab = MobilePrimaryTab(rawValue: startIdx)
                            MobileHaptics.selection()
                        }

                        if isScrubbing {
                            scrubCenterX = loc.x
                            let idx = tabIndex(at: loc.x, totalWidth: proxy.size.width, inset: inset)
                            if let hovered = MobilePrimaryTab(rawValue: idx), hovered != scrubHoverTab {
                                scrubHoverTab = hovered
                                MobileHaptics.selection()
                            }
                        }
                    }
                    .onEnded { value in
                        defer {
                            isScrubbing = false
                            scrubHoverTab = nil
                            dragStartTab = nil
                            didTriggerLibrarySwipeUp = false
                        }
                        guard !didTriggerLibrarySwipeUp else { return }

                        let endIdx = tabIndex(at: value.location.x, totalWidth: proxy.size.width, inset: inset)
                        let chosen = (isScrubbing ? scrubHoverTab : nil) ?? MobilePrimaryTab(rawValue: endIdx) ?? .library

                        // Re-tapping active `素材库` tab opens Directory & Filters directly
                        if !isScrubbing && chosen == .library && activeTab == .library {
                            MobileHaptics.light()
                            onOpenDirectoryAndFilters()
                            return
                        }

                        activatePrimaryTab(chosen, allowLibraryRetapDrawer: false)
                    }
            )
        }
        .frame(height: 60)
        .frame(maxWidth: .infinity)
    }

    private func activatePrimaryTab(_ chosen: MobilePrimaryTab, allowLibraryRetapDrawer: Bool = true) {
        if allowLibraryRetapDrawer && chosen == .library && activeTab == .library {
            MobileHaptics.light()
            onOpenDirectoryAndFilters()
            return
        }
        let targetCompactTab: CompactTab = switch chosen {
        case .library: .library
        case .inbox: .inbox
        case .moodboards: .moodboards
        }
        if activeTab != targetCompactTab {
            MobileHaptics.light()
            activeTab = targetCompactTab
        }
        lastPrimaryTab = chosen
    }

    @ViewBuilder
    private var scrubbingLensView: some View {
        if isScrubbing {
            Capsule()
                .fill(
                    reduceTransparency
                        ? MobileTheme.surfaceElevated(for: colorScheme)
                        : (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.86))
                )
                .overlay(
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.42 : 0.96),
                                MobileTheme.accent(for: colorScheme).opacity(0.28)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 10, y: 4)
                .scaleEffect(x: 1.06, y: 1.12)
        } else {
            Capsule()
                .fill(MobileTheme.accentSoft(for: colorScheme))
        }
    }

    private func tabIndex(at x: CGFloat, totalWidth: CGFloat, inset: CGFloat) -> Int {
        let count = MobilePrimaryTab.allCases.count
        let inner = max(1, totalWidth - inset * 2)
        let normalized = max(0, min(inner - 0.001, x - inset))
        return max(0, min(count - 1, Int((normalized / inner) * CGFloat(count))))
    }

    // MARK: - Default Right Companion Capsule (`⚙️` 1-Tap Settings + `🔍` Liquid Search)

    private func morphingRightCompanionCapsule(isMinimized: Bool) -> some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: 5) {
                Button {
                    MobileHaptics.light()
                    onSelectSettings()
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        Circle()
                            .fill(
                                activeTab == .settings
                                    ? MobileTheme.accentSoft(for: colorScheme)
                                    : MobileTheme.surfaceSubtle(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.72)
                            )
                            .frame(width: 44, height: 44)
                            .overlay {
                                Image(systemName: activeTab == .settings ? "gearshape.fill" : "gearshape")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(activeTab == .settings ? MobileTheme.accent(for: colorScheme) : .primary)
                            }

                        Circle()
                            .fill(syncStatusDotColor)
                            .frame(width: 9.5, height: 9.5)
                            .overlay(
                                Circle().strokeBorder(MobileTheme.surfaceElevated(for: colorScheme), lineWidth: 1.6)
                            )
                            .offset(x: -1, y: -1)
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(MobileTactileButtonStyle())
                .opacity(isMinimized ? 0 : 1)
                .scaleEffect(isMinimized && !reduceMotion ? 0.55 : 1.0)
                .allowsHitTesting(!isMinimized)
                .accessibilityHidden(isMinimized)
                .accessibilityLabel("设置")

                Button {
                    MobileHaptics.light()
                    enterSearchFromDock()
                } label: {
                    Circle()
                        .fill(MobileTheme.accentSoft(for: colorScheme))
                        .frame(width: 44, height: 44)
                        .overlay {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(MobileTheme.accent(for: colorScheme))
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(MobileTactileButtonStyle())
                .opacity(isMinimized ? 0 : 1)
                .allowsHitTesting(!isMinimized)
                .accessibilityHidden(isMinimized)
                .accessibilityLabel("搜图")
            }
            .padding(.horizontal, 7)
            .frame(width: 107, height: 60)

            minimizedRightSearchCircle
                .opacity(isMinimized ? 1 : 0)
                .scaleEffect(isMinimized || reduceMotion ? 1.0 : 0.78)
                .allowsHitTesting(isMinimized)
                .accessibilityHidden(!isMinimized)
        }
        .frame(width: isMinimized ? 48 : 107, height: isMinimized ? 48 : 60, alignment: .trailing)
        .clipShape(Capsule())
        .charkleFloatingCapsule(interactive: true)
    }

    // MARK: - Expanded Morph State: [Return Circle] [Settings Circle] [Liquid Search Bar]

    private func collapsedReturnCircle(isMinimized: Bool) -> some View {
        Button {
            MobileHaptics.light()
            if isMinimized {
                dockMinimizeController.expand()
                return
            }
            isSearchFieldFocused = false
            MobileKeyboard.dismiss()
            withAnimation(morphAnimation) {
                isSearchExpanded = false
                switch lastPrimaryTab {
                case .library: activeTab = .library
                case .inbox: activeTab = .inbox
                case .moodboards: activeTab = .moodboards
                }
            }
        } label: {
            Image(systemName: lastPrimaryTab.activeIcon)
                .font(.system(size: isMinimized ? 17.5 : 18, weight: .semibold))
                .foregroundStyle(isMinimized ? MobileTheme.accent(for: colorScheme, source: store.accentSource) : .primary)
                .frame(width: isMinimized ? 48 : 56, height: isMinimized ? 48 : 56)
                .contentShape(Circle())
        }
        .buttonStyle(MobileTactileButtonStyle())
        .charkleFloatingCapsule(interactive: true)
        .accessibilityLabel(isMinimized ? "展开搜索栏" : "返回\(lastPrimaryTab.title)")
    }

    private var detachedSettingsCircle: some View {
        Button {
            MobileHaptics.light()
            isSearchFieldFocused = false
            MobileKeyboard.dismiss()
            withAnimation(morphAnimation) {
                isSearchExpanded = false
            }
            onSelectSettings()
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "gearshape")
                    .font(.system(size: 17.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 56, height: 56)

                Circle()
                    .fill(syncStatusDotColor)
                    .frame(width: 9, height: 9)
                    .overlay(
                        Circle().strokeBorder(MobileTheme.surfaceElevated(for: colorScheme), lineWidth: 1.5)
                    )
                    .offset(x: -11, y: -11)
            }
            .contentShape(Circle())
        }
        .buttonStyle(MobileTactileButtonStyle())
        .charkleFloatingCapsule(interactive: true)
        .accessibilityLabel("打开设置")
    }

    private func morphingExpandedSearchCapsule(isMinimized: Bool) -> some View {
        Color.clear
            .frame(maxWidth: isMinimized ? 48 : .infinity)
            .frame(height: isMinimized ? 48 : 56)
            .onGeometryChange(for: CGFloat.self) { proxy in
                floor(proxy.size.width)
            } action: { _, width in
                if !isMinimized && width > 120 && abs(width - expandedSearchWidth) >= 2 {
                    expandedSearchWidth = width
                }
            }
            .overlay(alignment: .trailing) {
                expandedSearchCapsule
                    .frame(
                        width: isMinimized ? expandedSearchWidth : nil,
                        height: 56
                    )
                    .frame(maxWidth: isMinimized ? nil : .infinity)
                    .opacity(isMinimized ? 0 : 1)
                    .scaleEffect(isMinimized && !reduceMotion ? 0.84 : 1.0, anchor: .trailing)
                    .allowsHitTesting(!isMinimized)
                    .accessibilityHidden(isMinimized)
            }
            .overlay {
                minimizedRightSearchCircle
                    .opacity(isMinimized ? 1 : 0)
                    .scaleEffect(isMinimized || reduceMotion ? 1.0 : 0.72)
                    .allowsHitTesting(isMinimized)
                    .accessibilityHidden(!isMinimized)
            }
            .clipShape(Capsule())
            .charkleFloatingCapsule(interactive: true)
    }

    private var expandedSearchCapsule: some View {
        let trimmedQuery = store.criteria.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasQuery = !trimmedQuery.isEmpty
        let accentColor = MobileTheme.accent(for: colorScheme, source: store.accentSource)
        let showsTrailingAction = isSearchFieldFocused || hasQuery

        return HStack(spacing: 8) {
            Group {
                if store.isRunningSemanticSearch {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(
                            isSearchFieldFocused
                                ? accentColor
                                : MobileTheme.secondaryInk(for: colorScheme)
                        )
                }
            }
            .frame(width: 18, height: 18)

            TextField(
                searchScopeMode.placeholder,
                text: Binding(
                    get: { store.criteria.searchQuery },
                    set: { store.updateSearchQuery($0) }
                )
            )
            .font(.system(size: 14.5))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .focused($isSearchFieldFocused)
            .onSubmit {
                store.submitSearch()
                isSearchFieldFocused = false
                MobileKeyboard.dismiss()
            }

            if !store.criteria.searchQuery.isEmpty {
                Button {
                    MobileHaptics.light()
                    store.updateSearchQuery("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索词")
                .transition(reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity))
            }

            if showsTrailingAction {
                Button {
                    MobileHaptics.light()
                    if hasQuery {
                        store.submitSearch()
                    }
                    isSearchFieldFocused = false
                    MobileKeyboard.dismiss()
                } label: {
                    Circle()
                        .fill(
                            hasQuery
                                ? accentColor.opacity(colorScheme == .dark ? 0.24 : 0.16)
                                : MobileTheme.surfaceSubtle(for: colorScheme).opacity(colorScheme == .dark ? 0.72 : 0.90)
                        )
                        .frame(width: 38, height: 38)
                        .overlay {
                            Image(systemName: hasQuery ? "magnifyingglass" : "keyboard.chevron.compact.down")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(
                                    hasQuery
                                        ? accentColor
                                        : MobileTheme.secondaryInk(for: colorScheme)
                                )
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(MobileTactileButtonStyle())
                .accessibilityLabel(hasQuery ? "执行搜索" : "收起键盘")
                .transition(reduceMotion ? .opacity : .scale(scale: 0.72).combined(with: .opacity))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, showsTrailingAction ? 8 : 14)
        .frame(height: 56)
        .frame(maxWidth: .infinity)
        .contentShape(Capsule())
        .onTapGesture {
            if !isSearchFieldFocused {
                isSearchFieldFocused = true
            }
        }
        .animation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion), value: showsTrailingAction)
        .animation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion), value: hasQuery)
    }
}
