import CharkleCore
import Observation
import SwiftUI
import UIKit

/// Dual accent source matching macOS `CharkleAccentSource`:
/// calibrated Studio Cobalt by default, or live iOS/iPadOS system tint on demand.
enum MobileAccentSource: String, CaseIterable, Identifiable, Hashable, Sendable {
    case studio
    case system

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .studio: "工作室钴蓝"
        case .system: "跟随系统强调色"
        }
    }

    var shortTitle: String {
        switch self {
        case .studio: "工作室钴蓝"
        case .system: "跟随系统"
        }
    }

    var subtitle: String {
        switch self {
        case .studio: "校准工作室钴蓝，保持画布中性专注"
        case .system: "实时跟随系统辅助与外观强调色"
        }
    }
}

extension EnvironmentValues {
    @Entry var mobileAccentSource: MobileAccentSource = .studio
}

/// Canonical 4-step studio typography scale (`>= 12pt` floor for all readable UI copy),
/// aligned with desktop `CharkleTextStyle`. Hierarchy is expressed with weight, ink contrast,
/// and `.monospacedDigit()` rather than fragmented sub-12pt sizes.
enum MobileTextStyle: CGFloat, CaseIterable, Hashable, Sendable {
    /// `12pt` — Metadata, secondary subtitles, inspector specs, badges, pills.
    case caption = 12
    /// `13.5pt` — Standard mobile body text, buttons, inputs, sidebar/settings rows.
    case body = 13.5
    /// `16pt` — Section & sheet headers, empty-state headlines, modal card headings.
    case headline = 16
    /// `20pt` — Top-level page and hero titles.
    case title = 20
}

/// Charkle Mobile Design System Tokens — strictly aligned with root `DESIGN.md`
/// and macOS `CharkleTheme`.
///
/// Enforces 90–95% neutral gallery canvas, Studio Cobalt accent (`#2A60E0` / `#5B8DEF`),
/// zero violet/neon gradients, 4pt spacing scale, 0.5pt Retina hairlines, and concentric corners.
enum MobileTheme {
    // MARK: - Canonical 4-Step Studio Typography (`>= 12pt` Floor)

    static func text(
        _ style: MobileTextStyle,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> Font {
        .system(size: style.rawValue, weight: weight, design: design)
    }

    /// Standard Retina 1px interior hairline divider thickness (`0.5pt`).
    static let hairlineWidth: CGFloat = 0.5

    static func resolvedHairlineWidth(reduceTransparency: Bool) -> CGFloat {
        reduceTransparency ? 1.0 : hairlineWidth
    }

    static let studioAccentLightHex = "#2A60E0"
    static let studioAccentDarkHex = "#5B8DEF"
    static let studioAccentDarkFillHex = "#3A70E4"

    /// Star rating highlight gold.
    static let starGold = Color(charkleHex: "#E5B243")

    /// Document visual diff accents (red-cyan overlay / split curtain).
    static let diffDeleteTint = Color(charkleHex: "#D93B30")
    static let diffInsertTint = Color(charkleHex: "#0891B2")

    /// 10 calibrated low-saturation filter swatches from `DESIGN.md` §2.4.
    static let filterSwatches: [String] = [
        "#1E2024", "#5C6B73", "#3D5A80", "#4E7D96", "#6B8E76",
        "#D4A373", "#BA6B55", "#E5B243", "#C8B8A6", "#F0EEE9"
    ]

    /// Folder & video clip marker palette matching desktop neutral studio hues.
    static let folderPalette: [String] = [
        "#2A60E0", "#4E7D96", "#6B8E76", "#C98212",
        "#BA6B55", "#5C6B73", "#3D5A80", "#8A7968"
    ]

    static let clipMarkerPalette: [String] = [
        "#2A60E0", "#249A4B", "#C98212", "#D93B30", "#4E7D96", "#5C6B73"
    ]

    /// Calibrated neutral studio hues for smart sidebar categories.
    enum SmartCategoryInk {
        static let inbox = Color(charkleHex: "#4E7D96")
        static let recent = Color(charkleHex: "#6B8E76")
        static let untagged = Color(charkleHex: "#C98212")
        static let trash = Color(charkleHex: "#BA6B55")
    }

    static func vignettePlate(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#23252A") : Color(charkleHex: "#FAFAFA")
    }

    static func socialBrandColor(for platform: SocialPlatform) -> Color {
        switch platform {
        case .xiaohongshu: Color(charkleHex: "#FF2442")
        case .douyin: Color(charkleHex: "#161823")
        case .youtube: Color(charkleHex: "#FF0000")
        case .bilibili: Color(charkleHex: "#FB7299")
        case .pixiv: Color(charkleHex: "#0096FA")
        case .instagram: Color(charkleHex: "#D93B58")
        case .x, .threads, .bluesky: Color(charkleHex: "#52525B")
        case .unknown: Color(charkleHex: "#5C6069")
        }
    }

    static func galleryGround(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#141518") : Color(charkleHex: "#F5F5F6")
    }

    static func surfaceElevated(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#1C1D20") : Color(charkleHex: "#FFFFFF")
    }

    static func surfaceSubtle(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#25262B") : Color(charkleHex: "#F4F4F5")
    }

    static func sidebarBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#16171A") : Color(charkleHex: "#F2F2F3")
    }

    static func inspectorBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#1C1D20") : Color(charkleHex: "#FFFFFF")
    }

    static func inspectorFieldSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#25262B") : Color(charkleHex: "#F4F4F5")
    }

    static func hairline(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.065)
    }

    static func borderStrong(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14)
    }

    static func secondaryInk(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#A1A6B0") : Color(charkleHex: "#5C6069")
    }

    static func tertiaryInk(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#6E737D") : Color(charkleHex: "#8A8F99")
    }

    static func accent(for scheme: ColorScheme, source: MobileAccentSource = .studio) -> Color {
        switch source {
        case .studio:
            scheme == .dark ? Color(charkleHex: studioAccentDarkHex) : Color(charkleHex: studioAccentLightHex)
        case .system:
            Color(uiColor: .tintColor)
        }
    }

    static func accentSoft(for scheme: ColorScheme, source: MobileAccentSource = .studio) -> Color {
        accent(for: scheme, source: source).opacity(scheme == .dark ? 0.16 : 0.11)
    }

    static func accentBorder(for scheme: ColorScheme, source: MobileAccentSource = .studio) -> Color {
        accent(for: scheme, source: source).opacity(scheme == .dark ? 0.38 : 0.26)
    }

    static func accentButtonFill(for scheme: ColorScheme, source: MobileAccentSource = .studio) -> Color {
        switch source {
        case .studio:
            scheme == .dark ? Color(charkleHex: studioAccentDarkFillHex) : Color(charkleHex: studioAccentLightHex)
        case .system:
            Color(uiColor: .tintColor)
        }
    }

    static func accentButtonForeground(for scheme: ColorScheme, source: MobileAccentSource = .studio) -> Color {
        switch source {
        case .studio:
            return .white
        case .system:
            return .white
        }
    }

    static func positive(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#34C769") : Color(charkleHex: "#249A4B")
    }

    static func warning(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#F2B23E") : Color(charkleHex: "#C98212")
    }

    static func destructive(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(charkleHex: "#F2584D") : Color(charkleHex: "#D93B30")
    }

    static func ambientTint(from hex: String?, scheme: ColorScheme) -> Color {
        guard let hex else { return .clear }
        return Color(charkleHex: hex).opacity(scheme == .dark ? 0.10 : 0.06)
    }

    // MARK: - Desktop-Parity Color & Media Formatting Helpers

    /// Normalizes a user-entered hex string (`#RGB`, `RGB`, `#RRGGBB`, or `RRGGBB`) into uppercase `#RRGGBB`.
    nonisolated static func normalizedHex(_ raw: String) -> String? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
            .uppercased()
        guard cleaned.allSatisfy({ $0.isHexDigit }) else { return nil }
        if cleaned.count == 6 {
            return "#\(cleaned)"
        }
        if cleaned.count == 3 {
            let expanded = cleaned.map { "\($0)\($0)" }.joined()
            return "#\(expanded)"
        }
        return nil
    }

    /// Converts a SwiftUI `Color` into an uppercase sRGB `#RRGGBB` hex string.
    static func hexString(from color: Color) -> String? {
        let uiColor = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return String(
                format: "#%02X%02X%02X",
                Int((max(0, min(1, r)) * 255).rounded()),
                Int((max(0, min(1, g)) * 255).rounded()),
                Int((max(0, min(1, b)) * 255).rounded())
            )
        }
        guard let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = uiColor.cgColor.converted(to: srgbSpace, intent: .defaultIntent, options: nil),
              let comps = converted.components,
              comps.count >= 3 else {
            return nil
        }
        return String(
            format: "#%02X%02X%02X",
            Int((max(0, min(1, comps[0])) * 255).rounded()),
            Int((max(0, min(1, comps[1])) * 255).rounded()),
            Int((max(0, min(1, comps[2])) * 255).rounded())
        )
    }

    /// Semantic CIELAB tolerance tier matching macOS `CharkleColorFilterPopover`.
    static func colorToleranceLabel(_ value: Double) -> String {
        if value <= 20 { return "极近" }
        if value <= 34 { return "相近" }
        return "宽泛"
    }

    /// SF Symbol matching macOS `MainWindowView.mediaKindSymbol(for:)`.
    static func mediaKindSymbol(for kind: MediaKind) -> String {
        switch kind {
        case .image: "photo"
        case .animatedImage: "photo.stack"
        case .video: "video"
        case .webBookmark: "globe"
        case .document: "doc.text"
        case .designFile: "square.on.circle"
        case .audio: "waveform"
        case .model3D: "cube"
        }
    }

    enum Radius {
        static let dockOuter: CGFloat = 20
        static let popoverOuter: CGFloat = 16
        static let settingsOuter: CGFloat = 14
        static let dockInner: CGFloat = 12
        static let cardOuter: CGFloat = 12
        static let popoverInner: CGFloat = 10
        static let settingsInner: CGFloat = 8
        static let chip: CGFloat = 8
        static let cardInnerBadge: CGFloat = 6
        static let micro: CGFloat = 4
    }

    enum Space {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }
}

/// Role-mapped motion curves from `DESIGN.md` §6.2.
enum MobileMotion {
    static let enterSm = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.18)
    static let enterMd = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.24)
    static let settleStrong = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.22)
    static let exitSm = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.13)
    static let drawerEase = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.30)
    static let hoverPress = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.12)
    static let gestureSpring = Animation.spring(duration: 0.36, bounce: 0.10)
    static let reducedFade = Animation.easeOut(duration: 0.15)

    static func accessible(_ animation: Animation, reduced: Bool) -> Animation {
        reduced ? reducedFade : animation
    }
}

extension Color {
    nonisolated init(charkleHex raw: String) {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        var hexValue: UInt64 = 0
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&hexValue) else {
            self = Color(.systemGray)
            return
        }
        let r = Double((hexValue >> 16) & 0xFF) / 255.0
        let g = Double((hexValue >> 8) & 0xFF) / 255.0
        let b = Double(hexValue & 0xFF) / 255.0
        self = Color(red: r, green: g, blue: b)
    }
}

/// Restrained floating glass surface strictly for overlays above media/canvas:
/// - iOS 26+: real native Apple Liquid Glass (`.glassEffect(.regular.interactive(), in: shape)`),
///   matching macOS `charkleLiquidGlass` and iOS system Photos / TabView chrome.
/// - iOS 18–25: calibrated `.ultraThinMaterial` with specular rim highlight.
/// - Reduce Transparency: crisp high-contrast solid surface.
struct CharkleFloatingSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(MobileTheme.surfaceElevated(for: colorScheme), in: shape)
                .overlay(shape.strokeBorder(MobileTheme.borderStrong(for: colorScheme), lineWidth: 1))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.08), radius: 12, y: 4)
        } else if #available(iOS 26.0, *) {
            let base: Glass = tint != nil ? Glass.regular.tint(tint) : Glass.regular
            let resolved: Glass = interactive ? base.interactive() : base
            content
                .glassEffect(resolved, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    if let tint {
                        shape.fill(tint.opacity(0.08)).allowsHitTesting(false)
                    }
                }
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.24 : 0.80),
                                Color.white.opacity(colorScheme == .dark ? 0.06 : 0.22)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.08), radius: 14, y: 5)
        }
    }
}

struct CharkleGlassCluster<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 8, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

struct CharkleScrollEdgeSoftModifier: ViewModifier {
    let edges: Edge.Set

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: edges)
        } else {
            content
        }
    }
}

/// Resigns active first responder across the key window (including sibling overlays such as
/// the bottom Liquid Glass search capsule or pinned sidebar/picker search bars) the instant
/// a user begins dragging a scrollable surface.
@MainActor
enum MobileKeyboard {
    private(set) static var dismissSequence: UInt64 = 0

    static func dismiss() {
        dismissSequence &+= 1
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    /// Defers `resignFirstResponder` out of SwiftUI's non-animated `onScrollPhaseChange`
    /// transaction so UIKit always runs its native smooth keyboard-dismiss curve instead
    /// of snapping the keyboard and floating dock shut in 1 frame.
    static func dismissFromScroll() {
        dismissSequence &+= 1
        DispatchQueue.main.async {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
        }
    }
}

/// Tracks UIKit keyboard frame transitions and animates floating bottom docks in 1:1 lockstep
/// with iOS's native keyboard spring curve while allowing background tab stacks to stay
/// keyboard-safe-area-isolated (zero multi-thousand-card relayout hitch on dismiss).
@Observable
@MainActor
final class MobileKeyboardObserver {
    var bottomOverlap: CGFloat = 0
    var isVisible: Bool = false

    @ObservationIgnored
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let info = notification.userInfo
                let duration = (info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                let curveRaw = (info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int) ?? 7
                let endFrame = info?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                MainActor.assumeIsolated {
                    self?.applyKeyboardTransition(
                        endFrame: endFrame,
                        duration: duration,
                        curveRaw: curveRaw,
                        isHiding: false
                    )
                }
            }
        )
        observers.append(
            nc.addObserver(
                forName: UIResponder.keyboardWillHideNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let info = notification.userInfo
                let duration = (info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                let curveRaw = (info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int) ?? 7
                MainActor.assumeIsolated {
                    self?.applyKeyboardTransition(
                        endFrame: nil,
                        duration: duration,
                        curveRaw: curveRaw,
                        isHiding: true
                    )
                }
            }
        )
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func applyKeyboardTransition(
        endFrame: CGRect?,
        duration: Double,
        curveRaw: Int,
        isHiding: Bool
    ) {
        let targetOverlap: CGFloat
        if isHiding {
            targetOverlap = 0
        } else if let endFrame {
            targetOverlap = Self.resolvedOverlap(for: endFrame)
        } else {
            targetOverlap = 0
        }

        let targetVisible = targetOverlap > 1
        guard abs(targetOverlap - bottomOverlap) > 0.5 || targetVisible != isVisible else { return }

        let animation: Animation
        if UIAccessibility.isReduceMotionEnabled {
            animation = .easeOut(duration: 0.16)
        } else if curveRaw == 7 {
            // Critically damped spring (~95% settled at 0.25s, zero overshoot) matching iOS's
            // native keyboard slide curve (UIView.AnimationCurve 7).
            animation = .spring(duration: max(0.34, duration), bounce: 0)
        } else {
            switch curveRaw {
            case 0: animation = .easeInOut(duration: max(0.22, duration))
            case 1: animation = .easeIn(duration: max(0.22, duration))
            case 3: animation = .linear(duration: max(0.22, duration))
            default: animation = .easeOut(duration: max(0.22, duration))
            }
        }

        withAnimation(animation) {
            bottomOverlap = targetOverlap
            isVisible = targetVisible
        }
    }

    private static func resolvedOverlap(for endFrame: CGRect) -> CGFloat {
        guard endFrame.height > 1 else { return 0 }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        guard let window else { return 0 }
        let frameInWindow = window.convert(endFrame, from: nil)
        // Ignore detached floating iPad keyboards that do not dock to the bottom edge
        if frameInWindow.maxY < window.bounds.maxY - 24 {
            return 0
        }
        let rawOverlap = max(0, window.bounds.maxY - frameInWindow.minY)
        guard rawOverlap > 1 else { return 0 }
        return max(0, rawOverlap - window.safeAreaInsets.bottom)
    }
}

private struct CharkleDismissKeyboardOnScrollModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.immediately)
            .onScrollPhaseChange { _, newPhase in
                if newPhase == .interacting {
                    MobileKeyboard.dismissFromScroll()
                }
            }
    }
}

/// Coordinates Apple Music-style scroll-down minimization and scroll-up / tap expansion
/// of the iPhone floating Liquid Glass dock.
/// Observed ONLY inside the floating dock overlay so minimizing or expanding never invalidates
/// `RootShellView` or its mounted multi-thousand-card tab views.
@Observable
@MainActor
final class MobileDockMinimizeController {
    var isMinimized: Bool = false

    @ObservationIgnored
    private var pendingMinimizedTarget: Bool = false
    @ObservationIgnored
    private var stateGeneration: UInt64 = 0
    @ObservationIgnored
    private var isKeyboardVisible: Bool = false
    @ObservationIgnored
    private var lastManualExpandUptime: TimeInterval = 0
    @ObservationIgnored
    private var lastKeyboardDismissedUptime: TimeInterval = 0

    static func morphAnimation(reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled) -> Animation? {
        if reduceMotion {
            return nil
        }
        return .spring(response: 0.38, dampingFraction: 0.82)
    }

    /// Invoked from scroll observers; escapes `.onScrollGeometryChange`'s `disablesAnimations = true`
    /// transaction via `DispatchQueue.main.async` + generation token so stale queued minimize calls
    /// can never override a subsequent manual or scroll-up expand.
    func minimizeFromScroll() {
        guard !pendingMinimizedTarget, !isKeyboardVisible else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastManualExpandUptime >= 0.45 else { return }
        guard now - lastKeyboardDismissedUptime >= 0.45 else { return }
        stateGeneration &+= 1
        let expectedGen = stateGeneration
        pendingMinimizedTarget = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stateGeneration == expectedGen else { return }
            if self.isKeyboardVisible {
                self.pendingMinimizedTarget = false
                return
            }
            self.applyAnimatedState(true)
        }
    }

    /// Expands the dock from upward scroll or returning near top without cooldown drops,
    /// immediately invalidating any in-flight minimize request via `stateGeneration`.
    func expandFromScroll() {
        guard pendingMinimizedTarget || isMinimized else { return }
        stateGeneration &+= 1
        let expectedGen = stateGeneration
        pendingMinimizedTarget = false
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stateGeneration == expectedGen else { return }
            self.applyAnimatedState(false)
        }
    }

    func expand() {
        lastManualExpandUptime = ProcessInfo.processInfo.systemUptime
        stateGeneration &+= 1
        pendingMinimizedTarget = false
        guard isMinimized else { return }
        applyAnimatedState(false)
    }

    func setKeyboardVisible(_ visible: Bool) {
        isKeyboardVisible = visible
        if visible {
            stateGeneration &+= 1
            pendingMinimizedTarget = false
            if isMinimized {
                applyAnimatedState(false)
            }
        } else {
            lastKeyboardDismissedUptime = ProcessInfo.processInfo.systemUptime
        }
    }

    private func applyAnimatedState(_ minimized: Bool) {
        pendingMinimizedTarget = minimized
        guard isMinimized != minimized else { return }
        if UIAccessibility.isReduceMotionEnabled {
            var tx = Transaction(animation: nil)
            tx.disablesAnimations = true
            withTransaction(tx) {
                isMinimized = minimized
            }
        } else {
            var tx = Transaction(animation: .spring(response: 0.38, dampingFraction: 0.82))
            tx.disablesAnimations = false
            withTransaction(tx) {
                isMinimized = minimized
            }
        }
    }
}

private struct MobileDockMinimizeControllerKey: EnvironmentKey {
    static let defaultValue: MobileDockMinimizeController? = nil
}

extension EnvironmentValues {
    var mobileDockMinimizeController: MobileDockMinimizeController? {
        get { self[MobileDockMinimizeControllerKey.self] }
        set { self[MobileDockMinimizeControllerKey.self] = newValue }
    }
}

private struct DockScrollSample: Equatable {
    let step: Int
    let nearTop: Bool
    let canScroll: Bool
}

/// Triggers Apple Music-style bottom dock minimization on downward scroll and smooth expansion
/// on upward scroll (or returning near top), while clamping top/bottom rubber-band overscroll
/// so edge bounces never cause false toggles.
private struct CharkleMinimizeDockOnScrollModifier: ViewModifier {
    let isEnabled: Bool
    @Environment(\.mobileDockMinimizeController) private var controller

    @State private var isUserScrolling: Bool = false
    @State private var lastY: CGFloat = 0
    @State private var lastDirection: Int = 0
    @State private var directionAnchorY: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, newPhase in
                switch newPhase {
                case .interacting:
                    isUserScrolling = true
                    lastDirection = 0
                    directionAnchorY = lastY
                case .decelerating:
                    break
                case .idle, .tracking, .animating:
                    isUserScrolling = false
                    lastDirection = 0
                    directionAnchorY = lastY
                @unknown default:
                    isUserScrolling = false
                }
            }
            .onScrollGeometryChange(for: DockScrollSample.self) { geo in
                let rawY = geo.contentOffset.y + geo.contentInsets.top
                let maxScrollableY = max(
                    0,
                    geo.contentSize.height + geo.contentInsets.top + geo.contentInsets.bottom - geo.containerSize.height
                )
                let clampedY = min(max(0, rawY), maxScrollableY)
                return DockScrollSample(
                    step: Int(floor(clampedY / 8.0)),
                    nearTop: clampedY <= 16,
                    canScroll: maxScrollableY > 64
                )
            } action: { _, sample in
                let y = CGFloat(sample.step) * 8.0
                let prevY = lastY
                lastY = y
                guard isEnabled, let controller else { return }

                if sample.nearTop {
                    lastDirection = 0
                    directionAnchorY = y
                    controller.expandFromScroll()
                    return
                }

                guard isUserScrolling else {
                    lastDirection = 0
                    directionAnchorY = y
                    return
                }

                guard abs(y - prevY) >= 1 else { return }
                let dir = y > prevY ? 1 : -1
                if dir != lastDirection {
                    lastDirection = dir
                    directionAnchorY = prevY
                }

                if dir > 0 {
                    if sample.canScroll, y >= 48, (y - directionAnchorY) >= 32 {
                        controller.minimizeFromScroll()
                    }
                } else {
                    if (directionAnchorY - y) >= 24 {
                        controller.expandFromScroll()
                    }
                }
            }
    }
}

extension View {
    func charkleFloatingCapsule(interactive: Bool = true, tint: Color? = nil) -> some View {
        modifier(CharkleFloatingSurfaceModifier(shape: Capsule(), interactive: interactive, tint: tint))
    }

    func charkleFloatingCircle(interactive: Bool = true, tint: Color? = nil) -> some View {
        modifier(CharkleFloatingSurfaceModifier(shape: Circle(), interactive: interactive, tint: tint))
    }

    func charkleFloatingCard(
        cornerRadius: CGFloat = MobileTheme.Radius.dockOuter,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(
            CharkleFloatingSurfaceModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                interactive: interactive,
                tint: tint
            )
        )
    }

    func charkleScrollEdgeSoft(for edges: Edge.Set = .top) -> some View {
        modifier(CharkleScrollEdgeSoftModifier(edges: edges))
    }

    func charkleDismissKeyboardOnScroll() -> some View {
        modifier(CharkleDismissKeyboardOnScrollModifier())
    }

    func charkleMinimizeDockOnScroll(enabled: Bool = true) -> some View {
        modifier(CharkleMinimizeDockOnScrollModifier(isEnabled: enabled))
    }
}

struct MobileTactileButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(MobileMotion.accessible(MobileMotion.hoverPress, reduced: reduceMotion), value: configuration.isPressed)
    }
}

enum MobileHaptics {
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func light() {
        lightGenerator.impactOccurred()
    }

    static func medium() {
        mediumGenerator.impactOccurred()
    }

    static func selection() {
        selectionGenerator.selectionChanged()
    }

    static func success() {
        notificationGenerator.notificationOccurred(.success)
    }

    static func warning() {
        notificationGenerator.notificationOccurred(.warning)
    }

    static func error() {
        notificationGenerator.notificationOccurred(.error)
    }
}

enum MobileFormatters {
    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func relativeDate(_ date: Date) -> String {
        relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }

    /// `m:ss` / `h:mm:ss`, matching the macOS inspector.
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

/// Shared waterfall masonry geometry aligned 1:1 with desktop `MasonryLayoutEngine`.
enum MobileMasonryLayout {
    static let desktopAspectRange: ClosedRange<CGFloat> = 0.55...2.15

    /// Mirrors `MasonryLayoutEngine.effectiveAspectRatio(for:clampedRange:)` from desktop `CharkleCanvas`,
    /// with an orientation-mismatch guard when a decoded thumbnail reveals real pixel proportions.
    static func effectiveAspectRatio(
        for asset: AssetRecord,
        loadedImage: UIImage? = nil,
        clampedRange: ClosedRange<CGFloat> = desktopAspectRange
    ) -> CGFloat {
        let metadataRatio: CGFloat = switch asset.mediaKind {
        case .audio:
            1.55
        case .webBookmark:
            if asset.isSocialPost {
                asset.pixelWidth > 0 && asset.pixelHeight > 0
                    ? CGFloat(asset.aspectRatio)
                    : (asset.richMetadata?.socialPost?.platform.isVerticalFeedPlatform == true
                        ? 0.625
                        : (asset.richMetadata?.socialPost?.platform.isVideoPlatform == true ? 1.26 : 1.12))
            } else if asset.isGitHubRepo {
                asset.pixelWidth > 0 && asset.pixelHeight > 0 ? CGFloat(asset.aspectRatio) : 1.32
            } else {
                asset.pixelWidth > 0 && asset.pixelHeight > 0 ? CGFloat(asset.aspectRatio) : 1.6
            }
        case .document:
            asset.fileName.lowercased().hasSuffix(".swatch") ? 1.0 : 0.84
        case .model3D:
            asset.pixelWidth > 0 && asset.pixelHeight > 0 ? CGFloat(asset.aspectRatio) : 1.0
        default:
            CGFloat(asset.aspectRatio)
        }

        let resolvedRaw: CGFloat
        if let loadedImage, loadedImage.size.width > 0, loadedImage.size.height > 0 {
            let imgRatio = loadedImage.size.width / loadedImage.size.height
            let missingMeta = asset.pixelWidth <= 0 || asset.pixelHeight <= 0
            let orientationMismatch = (imgRatio > 1.06 && metadataRatio < 0.94)
                || (imgRatio < 0.94 && metadataRatio > 1.06)
            if missingMeta || orientationMismatch {
                resolvedRaw = imgRatio
            } else {
                resolvedRaw = metadataRatio
            }
        } else {
            resolvedRaw = metadataRatio
        }

        return max(clampedRange.lowerBound, min(clampedRange.upperBound, resolvedRaw))
    }

    static func resolvedColumnCount(for width: CGFloat, isCompact: Bool, override: Int?) -> Int {
        let minCols = isCompact ? 1 : 2
        let maxCols = isCompact ? 5 : 7
        if let override {
            return max(minCols, min(maxCols, override))
        }
        if width >= 1_100 { return 5 }
        if width >= 820 { return 4 }
        if width >= 580 { return 3 }
        return 2
    }

    static func adaptiveSpacing(for colCount: Int, isCompact: Bool) -> CGFloat {
        switch colCount {
        case 1: return 12
        case 2: return isCompact ? 8 : 12
        case 3: return isCompact ? 5 : 10
        case 4: return isCompact ? 3 : 8
        default: return 2
        }
    }

    static func adaptiveCornerRadius(for colCount: Int) -> CGFloat {
        switch colCount {
        case 1, 2: return MobileTheme.Radius.cardOuter
        case 3: return MobileTheme.Radius.chip
        case 4: return MobileTheme.Radius.cardInnerBadge
        default: return MobileTheme.Radius.micro
        }
    }

    static func distributeIntoColumns(_ items: [AssetRecord], count: Int) -> [[AssetRecord]] {
        let safeCount = max(1, count)
        var columns = Array(repeating: [AssetRecord](), count: safeCount)
        var heights = Array(repeating: Double(0), count: safeCount)

        for asset in items {
            var shortestIdx = 0
            var shortestHeight = heights[0]
            if safeCount > 1 {
                for idx in 1..<safeCount where heights[idx] < shortestHeight - 0.005 {
                    shortestHeight = heights[idx]
                    shortestIdx = idx
                }
            }
            columns[shortestIdx].append(asset)
            let clampedRatio = Double(effectiveAspectRatio(for: asset))
            heights[shortestIdx] += (1.0 / clampedRatio) + 0.08
        }
        return columns
    }
}
