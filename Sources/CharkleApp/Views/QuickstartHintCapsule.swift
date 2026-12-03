import CharkleCore
import SwiftUI

/// Lightweight, non-focus-stealing bottom-center contextual hint capsule.
///
/// Design invariants:
/// - Never claims keyboard focus or intercepts Space / arrow keys.
/// - Outer positioning frame is completely click-through (`allowsHitTesting(false)`);
///   only the capsule itself accepts clicks.
/// - Follows M5 asymmetric motion: enter `enterSm` (180ms, offset y 8->0, scale 0.96->1),
///   exit `exitSm` (130ms, offset y 4), reduced motion -> fade only.
public struct QuickstartHintCapsuleOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let activeHint: QuickstartHintID?
    public let jumpAnywhereShortcut: String
    public let bottomClearance: CGFloat
    public let leadingChromeInset: CGFloat
    public let trailingChromeInset: CGFloat
    public let onDismiss: (QuickstartHintID) -> Void

    public init(
        activeHint: QuickstartHintID?,
        jumpAnywhereShortcut: String = "⌘J",
        bottomClearance: CGFloat = 20,
        leadingChromeInset: CGFloat = 0,
        trailingChromeInset: CGFloat = 0,
        onDismiss: @escaping (QuickstartHintID) -> Void
    ) {
        self.activeHint = activeHint
        self.jumpAnywhereShortcut = jumpAnywhereShortcut
        self.bottomClearance = bottomClearance
        self.leadingChromeInset = leadingChromeInset
        self.trailingChromeInset = trailingChromeInset
        self.onDismiss = onDismiss
    }

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    private var capsuleTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity
                .combined(with: .offset(y: 8))
                .combined(with: .scale(scale: 0.96, anchor: .bottom)),
            removal: .opacity
                .combined(with: .offset(y: 4))
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if let hint = activeHint {
                capsuleBody(for: hint)
                    .id(hint)
                    .transition(capsuleTransition)
                    .allowsHitTesting(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, bottomClearance)
        .padding(.leading, leadingChromeInset)
        .padding(.trailing, trailingChromeInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(activeHint != nil)
        .animation(
            CharkleMotion.enterExit(
                activeHint != nil,
                enter: CharkleMotion.enterSm,
                exit: CharkleMotion.exitSm,
                reduced: reduceMotion
            ),
            value: activeHint
        )
        .animation(
            CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion),
            value: bottomClearance
        )
    }

    private func capsuleBody(for hint: QuickstartHintID) -> some View {
        HStack(spacing: 10) {
            Image(systemName: iconName(for: hint))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(activeAccent)

            hintMessage(for: hint)

            Button("知道了") {
                onDismiss(hint)
            }
            .buttonStyle(CharkleButtonStyle(.subtle, size: .xs, cornerRadius: 999))
            .focusable(false)
            .fixedSize()
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .charkleLiquidGlass(.regular, in: Capsule(style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func iconName(for hint: QuickstartHintID) -> String {
        switch hint {
        case .previewWithSpace: "eye"
        case .organizeWithContextMenu: "folder"
        case .jumpAnywhere: "command"
        case .longPressActions: "hand.tap"
        }
    }

    @ViewBuilder
    private func hintMessage(for hint: QuickstartHintID) -> some View {
        switch hint {
        case .previewWithSpace:
            HStack(spacing: 5) {
                Text("按")
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
                inlineKeycap("空格")
                Text("快速预览")
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("按 空格 快速预览")

        case .organizeWithContextMenu:
            Text("右键素材可以移到文件夹、加标签")
                .font(CharkleTheme.text(.body, weight: .medium))
                .foregroundStyle(.primary)

        case .jumpAnywhere:
            HStack(spacing: 5) {
                Text("按")
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
                inlineKeycap(jumpAnywhereShortcut)
                Text("快速跳转到任何文件夹、标签和情绪板")
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("按 \(jumpAnywhereShortcut) 快速跳转到任何文件夹、标签和情绪板")

        case .longPressActions:
            Text("长按素材可以整理、分享或加入情绪板")
                .font(CharkleTheme.text(.body, weight: .medium))
                .foregroundStyle(.primary)
        }
    }

    private func inlineKeycap(_ key: String) -> some View {
        Text(key)
            .font(CharkleTheme.text(.caption, weight: .semibold, design: .monospaced))
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                CharkleTheme.surfaceSubtle(for: colorScheme),
                in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                    .strokeBorder(
                        CharkleTheme.hairline(for: colorScheme),
                        lineWidth: reduceTransparency ? 1 : CharkleTheme.hairlineWidth
                    )
            )
    }
}
