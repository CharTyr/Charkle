import CharkleCore
import SwiftUI

// MARK: - Unified Mobile Native Button Family (Matching Desktop CharkleButtonStyle)

enum MobileButtonVariant: String, CaseIterable, Hashable, Sendable {
    case accent
    case standard
    case subtle
    case destructive
}

enum MobileButtonSize: String, CaseIterable, Hashable, Sendable {
    case xs
    case sm
    case md
    case icon
}

struct MobileButtonStyle: ButtonStyle {
    let variant: MobileButtonVariant
    let size: MobileButtonSize
    let fullWidth: Bool
    let cornerRadius: CGFloat?
    let iconDimension: CGFloat

    init(
        _ variant: MobileButtonVariant = .standard,
        size: MobileButtonSize = .sm,
        fullWidth: Bool = false,
        cornerRadius: CGFloat? = nil,
        iconDimension: CGFloat = 34
    ) {
        self.variant = variant
        self.size = size
        self.fullWidth = fullWidth
        self.cornerRadius = cornerRadius
        self.iconDimension = iconDimension
    }

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            variant: variant,
            size: size,
            fullWidth: fullWidth,
            cornerRadius: cornerRadius,
            iconDimension: iconDimension
        )
    }

    private struct BodyView: View {
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.mobileAccentSource) private var accentSource
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.isEnabled) private var isEnabled

        let configuration: Configuration
        let variant: MobileButtonVariant
        let size: MobileButtonSize
        let fullWidth: Bool
        let cornerRadius: CGFloat?
        let iconDimension: CGFloat

        private var resolvedRadius: CGFloat {
            cornerRadius ?? MobileTheme.Radius.chip
        }

        private var fontWeight: Font.Weight {
            switch variant {
            case .accent: .semibold
            case .standard, .subtle, .destructive: .medium
            }
        }

        private var font: Font {
            switch size {
            case .xs: MobileTheme.text(.caption, weight: fontWeight)
            case .sm, .md, .icon: MobileTheme.text(.body, weight: fontWeight)
            }
        }

        private var controlHeight: CGFloat {
            switch size {
            case .xs: 28
            case .sm: 34
            case .md: 40
            case .icon: iconDimension
            }
        }

        private var horizontalPadding: CGFloat {
            switch size {
            case .xs: 10
            case .sm: 12
            case .md: 16
            case .icon: 0
            }
        }

        var body: some View {
            let pressed = configuration.isPressed && isEnabled
            let shape = RoundedRectangle(cornerRadius: resolvedRadius, style: .continuous)
            let strokeWidth = MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency)

            configuration.label
                .font(font)
                .foregroundStyle(foregroundColor)
                .padding(.horizontal, horizontalPadding)
                .frame(
                    minWidth: size == .icon ? iconDimension : nil,
                    maxWidth: fullWidth ? .infinity : (size == .icon ? iconDimension : nil),
                    minHeight: controlHeight,
                    maxHeight: size == .icon ? iconDimension : nil
                )
                .background(backgroundFill(pressed: pressed), in: shape)
                .overlay {
                    if let stroke = borderColor {
                        shape
                            .strokeBorder(stroke, lineWidth: strokeWidth)
                            .allowsHitTesting(false)
                    }
                }
                .scaleEffect(pressed && !reduceMotion ? 0.975 : 1.0)
                .opacity(isEnabled ? (pressed ? 0.88 : 1.0) : 0.42)
                .contentShape(shape)
                .animation(MobileMotion.accessible(MobileMotion.hoverPress, reduced: reduceMotion), value: pressed)
        }

        private var foregroundColor: Color {
            switch variant {
            case .accent:
                MobileTheme.accentButtonForeground(for: colorScheme, source: accentSource)
            case .standard:
                Color.primary.opacity(0.92)
            case .subtle:
                Color.primary.opacity(0.84)
            case .destructive:
                MobileTheme.destructive(for: colorScheme)
            }
        }

        private func backgroundFill(pressed: Bool) -> Color {
            switch variant {
            case .accent:
                return MobileTheme.accentButtonFill(for: colorScheme, source: accentSource)
            case .standard:
                return pressed
                    ? MobileTheme.borderStrong(for: colorScheme).opacity(0.55)
                    : MobileTheme.surfaceSubtle(for: colorScheme)
            case .subtle:
                return pressed ? MobileTheme.surfaceSubtle(for: colorScheme) : .clear
            case .destructive:
                return MobileTheme.destructive(for: colorScheme).opacity(pressed ? 0.18 : 0.10)
            }
        }

        private var borderColor: Color? {
            switch variant {
            case .accent:
                return reduceTransparency ? MobileTheme.borderStrong(for: colorScheme) : nil
            case .standard:
                return reduceTransparency
                    ? MobileTheme.borderStrong(for: colorScheme)
                    : MobileTheme.hairline(for: colorScheme)
            case .subtle:
                return nil
            case .destructive:
                return MobileTheme.destructive(for: colorScheme).opacity(0.24)
            }
        }
    }
}

// MARK: - Hairline-Divided De-Carded Inspector Section (Matching Desktop CharkleInspectorSection)

/// Precision hairline-divided inspector section rendered directly on `MobileTheme.inspectorBackground`
/// without redundant card-in-card shells, matching macOS `CharkleInspectorSection`.
/// iPad inspector reorder actions shown on a section header's context menu (long press / right click).
struct MobileInspectorSectionMenuActions {
    var canMoveUp: Bool
    var canMoveDown: Bool
    var isCollapsed: Bool
    var isCustomized: Bool
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void
    var onMoveToTop: () -> Void
    var onMoveToBottom: () -> Void
    var onToggleCollapse: () -> Void
    var onHide: () -> Void
    var onReset: () -> Void
}

private struct MobileInspectorSectionMenuKey: EnvironmentKey {
    static let defaultValue: MobileInspectorSectionMenuActions? = nil
}

extension EnvironmentValues {
    var mobileInspectorSectionMenu: MobileInspectorSectionMenuActions? {
        get { self[MobileInspectorSectionMenuKey.self] }
        set { self[MobileInspectorSectionMenuKey.self] = newValue }
    }
}

struct MobileInspectorSection<HeaderTrailing: View, Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mobileInspectorSectionMenu) private var sectionMenu

    let title: String
    let showsTopDivider: Bool
    let isExpanded: Binding<Bool>?
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let contentSpacing: CGFloat
    private let headerTrailing: HeaderTrailing
    private let content: Content

    init(
        _ title: String,
        showsTopDivider: Bool = true,
        isExpanded: Binding<Bool>? = nil,
        horizontalPadding: CGFloat = 16,
        verticalPadding: CGFloat = 12,
        contentSpacing: CGFloat = 10,
        @ViewBuilder headerTrailing: () -> HeaderTrailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.showsTopDivider = showsTopDivider
        self.isExpanded = isExpanded
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.contentSpacing = contentSpacing
        self.headerTrailing = headerTrailing()
        self.content = content()
    }

    private var effectivelyExpanded: Bool {
        isExpanded?.wrappedValue ?? true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsTopDivider {
                Rectangle()
                    .fill(MobileTheme.hairline(for: colorScheme))
                    .frame(height: MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency))
            }

            VStack(alignment: .leading, spacing: effectivelyExpanded ? contentSpacing : 0) {
                HStack(spacing: 8) {
                    if let isExpanded {
                        Button {
                            MobileHaptics.light()
                            withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
                                isExpanded.wrappedValue.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                                    .frame(width: 12, height: 12)
                                Text(title)
                                    .font(MobileTheme.text(.caption, weight: .semibold))
                                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                            }
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(title)
                            .font(MobileTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }

                    headerTrailing
                }
                .contextMenu {
                    if let sectionMenu {
                        Button("上移", systemImage: "arrow.up", action: sectionMenu.onMoveUp)
                            .disabled(!sectionMenu.canMoveUp)
                        Button("下移", systemImage: "arrow.down", action: sectionMenu.onMoveDown)
                            .disabled(!sectionMenu.canMoveDown)
                        Button("移至顶部", systemImage: "arrow.up.to.line", action: sectionMenu.onMoveToTop)
                            .disabled(!sectionMenu.canMoveUp)
                        Button("移至底部", systemImage: "arrow.down.to.line", action: sectionMenu.onMoveToBottom)
                            .disabled(!sectionMenu.canMoveDown)
                        Divider()
                        Button(
                            sectionMenu.isCollapsed ? "展开此板块" : "折叠此板块",
                            systemImage: sectionMenu.isCollapsed ? "chevron.down" : "chevron.up",
                            action: sectionMenu.onToggleCollapse
                        )
                        Button("隐藏此板块", systemImage: "eye.slash", action: sectionMenu.onHide)
                        if sectionMenu.isCustomized {
                            Divider()
                            Button("恢复默认设置", systemImage: "arrow.counterclockwise", action: sectionMenu.onReset)
                        }
                    }
                }

                if effectivelyExpanded {
                    content
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, effectivelyExpanded ? verticalPadding : max(8, verticalPadding - 4))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension MobileInspectorSection where HeaderTrailing == EmptyView {
    init(
        _ title: String,
        showsTopDivider: Bool = true,
        isExpanded: Binding<Bool>? = nil,
        horizontalPadding: CGFloat = 16,
        verticalPadding: CGFloat = 12,
        contentSpacing: CGFloat = 10,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title,
            showsTopDivider: showsTopDivider,
            isExpanded: isExpanded,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            contentSpacing: contentSpacing,
            headerTrailing: { EmptyView() },
            content: content
        )
    }
}

// MARK: - Unified Compact Dropdown Menu Trigger (Matching Desktop CharkleMenuTrigger)

struct MobileMenuTriggerLabel: View {
    let title: String
    var systemImage: String? = nil
    var tint: Color? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let fg = tint ?? MobileTheme.accent(for: colorScheme, source: accentSource)
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(MobileTheme.text(.caption, weight: .medium))
            }
            Text(title)
                .font(MobileTheme.text(.body, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down")
                .font(MobileTheme.text(.caption, weight: .semibold))
                .foregroundStyle(fg.opacity(0.75))
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            MobileTheme.inspectorFieldSurface(for: colorScheme),
            in: RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
                .strokeBorder(
                    MobileTheme.hairline(for: colorScheme),
                    lineWidth: MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency)
                )
        )
    }
}

// MARK: - Hairline Spec Row

struct MobileInspectorSpecRow: View {
    let label: String
    let value: String
    var isTechnicalValue: Bool = false
    var lineLimit: Int? = nil
    /// When set, tapping the row copies this value (e.g. raw `1920×1080`) and calls `onCopy`.
    var copyValue: String? = nil
    var onCopy: ((String) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let copyValue {
            Button {
                UIPasteboard.general.string = copyValue
                MobileHaptics.light()
                onCopy?(copyValue)
            } label: {
                row(showsCopyGlyph: true)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("轻点复制")
        } else {
            row(showsCopyGlyph: false)
        }
    }

    private func row(showsCopyGlyph: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(MobileTheme.text(.caption))
                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                .frame(minWidth: 54, alignment: .leading)
            Spacer(minLength: 4)
            Text(value)
                .font(
                    isTechnicalValue
                        ? MobileTheme.text(.caption, design: .monospaced)
                        : MobileTheme.text(.caption).monospacedDigit()
                )
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: lineLimit != nil)
                .textSelection(.enabled)
            if showsCopyGlyph {
                Image(systemName: "doc.on.doc")
                    .font(MobileTheme.text(.caption))
                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                    .accessibilityHidden(true)
            }
        }
    }
}
