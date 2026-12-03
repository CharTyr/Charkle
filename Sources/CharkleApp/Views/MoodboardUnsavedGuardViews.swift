import CharkleCore
import SwiftUI

/// Persistent top-trailing canvas capsule surfaced only after a moodboard save failure (R1 / C1).
/// Automatically transitions between "未保存 | 重试" and "正在保存…" without flashing or firing repeat toasts.
public struct MoodboardUnsavedStatusPill: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource

    public let moodboards: MoodboardStore

    public init(moodboards: MoodboardStore) {
        self.moodboards = moodboards
    }

    public var body: some View {
        if moodboards.showsPersistentUnsavedIndicator {
            let isRetryingNow = (moodboards.saveState == .saving)
            let reason = moodboards.saveFailureMessage ?? moodboards.lastError ?? "无法写入素材库数据库"

            HStack(spacing: 8) {
                if isRetryingNow {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在保存…")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(CharkleTheme.warning(for: colorScheme))
                        Text("未保存")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }

                    Rectangle()
                        .fill(CharkleTheme.hairline(for: colorScheme))
                        .frame(width: CharkleTheme.hairlineWidth, height: 14)

                    Button {
                        Task { await moodboards.retrySaveNow() }
                    } label: {
                        Text("重试")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(CharkleTheme.accent(for: colorScheme, source: accentSource))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 34)
            .charkleLiquidGlass(.regular, in: Capsule(style: .continuous), interactive: !isRetryingNow)
            .charkleTooltip(
                isRetryingNow ? "正在尝试保存当前情绪板…" : "保存失败：\(reason)",
                group: "topbar-actions",
                edge: .bottom
            )
            .accessibilityElement(children: .contain)
        }
    }
}

/// Blocking D2 modal overlay presented when leaving an active moodboard with unsaved edits
/// after an immediate save attempt fails.
public struct MoodboardLeaveConfirmationOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let prompt: PendingMoodboardLeavePrompt
    public let onRetrySave: () -> Void
    public let onDiscardChanges: () -> Void
    public let onStay: () -> Void

    public init(
        prompt: PendingMoodboardLeavePrompt,
        onRetrySave: @escaping () -> Void,
        onDiscardChanges: @escaping () -> Void,
        onStay: @escaping () -> Void
    ) {
        self.prompt = prompt
        self.onRetrySave = onRetrySave
        self.onDiscardChanges = onDiscardChanges
        self.onStay = onStay
    }

    public var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
        let strokeColor: Color = reduceTransparency
            ? (colorScheme == .dark ? Color.white.opacity(0.22) : Color.black.opacity(0.18))
            : CharkleTheme.hairline(for: colorScheme)

        ZStack {
            CharkleModalBackdrop()

            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(CharkleTheme.warning(for: colorScheme))
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前情绪板有未保存的修改")
                            .font(CharkleTheme.text(.headline, weight: .semibold))
                            .foregroundStyle(.primary)

                        Text("「\(prompt.boardTitle)」尚未保存到素材库（\(prompt.errorMessage)）。现在离开可能会丢失未保存的修改。")
                            .font(CharkleTheme.text(.body))
                            .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                CharkleHairlineDivider()

                HStack(spacing: 8) {
                    Button("放弃修改", role: .destructive) {
                        onDiscardChanges()
                    }
                    .buttonStyle(.charkle(.destructive, size: .sm))
                    .disabled(prompt.isRetrying)

                    Spacer(minLength: 0)

                    Button("留在此处", role: .cancel) {
                        onStay()
                    }
                    .buttonStyle(.charkle(.standard, size: .sm))
                    .keyboardShortcut(.cancelAction)
                    .disabled(prompt.isRetrying)

                    Button {
                        onRetrySave()
                    } label: {
                        HStack(spacing: 5) {
                            if prompt.isRetrying {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text(prompt.isRetrying ? "正在保存…" : "重试保存")
                        }
                    }
                    .buttonStyle(.charkle(.accent, size: .sm))
                    .keyboardShortcut(.defaultAction)
                    .disabled(prompt.isRetrying)
                }
            }
            .padding(20)
            .frame(maxWidth: 440, alignment: .leading)
            .background(CharkleTheme.surfaceElevated(for: colorScheme), in: cardShape)
            .overlay(
                cardShape.strokeBorder(
                    strokeColor,
                    lineWidth: reduceTransparency ? 1.0 : CharkleTheme.hairlineWidth
                )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.44 : 0.14),
                radius: reduceTransparency ? 0 : 28,
                y: reduceTransparency ? 0 : 12
            )
            .padding(24)
        }
        .ignoresSafeArea(.all)
        .transition(.opacity)
        .animation(CharkleMotion.accessible(CharkleMotion.enterSm, reduced: reduceMotion), value: prompt.isRetrying)
    }
}

/// Lightweight hairline save-failure row rendered inside `InspectorView.moodboardRightRail`
/// without nested card framing (R1 / native-design-system).
public struct MoodboardInspectorSaveStatusRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource

    public let moodboards: MoodboardStore

    public init(moodboards: MoodboardStore) {
        self.moodboards = moodboards
    }

    public var body: some View {
        if moodboards.showsPersistentUnsavedIndicator {
            let isRetrying = (moodboards.saveState == .saving)
            let reason = moodboards.saveFailureMessage ?? moodboards.lastError ?? "无法写入素材库数据库"

            VStack(alignment: .leading, spacing: 6) {
                CharkleHairlineDivider()

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if isRetrying {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(CharkleTheme.warning(for: colorScheme))
                    }

                    Text(isRetrying ? "正在重新保存情绪板…" : "未保存：\(reason)")
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !isRetrying {
                        Button("重试保存") {
                            Task { await moodboards.retrySaveNow() }
                        }
                        .buttonStyle(.plain)
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(CharkleTheme.accent(for: colorScheme, source: accentSource))
                        .fixedSize()
                    }
                }
            }
            .padding(.top, 2)
        }
    }
}
