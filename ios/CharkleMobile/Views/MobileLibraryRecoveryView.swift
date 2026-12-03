import CharkleCore
import SwiftUI
import UIKit

/// Blocking recovery screen shown when the real local library cannot open at launch (R2 / D1 / D5 / C6).
///
/// Prevents mounting `RootShellView` or accepting temporary in-memory writes until the library opens cleanly.
/// Strictly limited to two D5 actions: "重试" and "复制路径与错误信息" (no backup export, no quit button).
struct MobileLibraryRecoveryView: View {
    let failure: LibraryOpenFailure
    let isRetrying: Bool
    let blockedOpenNotice: String?
    let onRetry: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isTechnicalDetailsExpanded: Bool = false
    @State private var didCopyDiagnostics: Bool = false
    @State private var copyFeedbackResetTask: Task<Void, Never>? = nil

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: MobileTheme.Radius.popoverOuter, style: .continuous)
        let strokeWidth = MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency)
        let strokeColor = reduceTransparency
            ? MobileTheme.borderStrong(for: colorScheme)
            : MobileTheme.hairline(for: colorScheme)

        ZStack {
            MobileTheme.galleryGround(for: colorScheme)
                .ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: MobileTheme.Space.lg) {
                        headerSection
                        reasonSection
                        if let blockedOpenNotice, !blockedOpenNotice.isEmpty {
                            blockedOpenNoticeBanner(blockedOpenNotice)
                        }
                        locationSection
                        technicalDetailsSection
                        Divider()
                            .overlay(MobileTheme.hairline(for: colorScheme))
                        actionButtonsSection
                    }
                    .padding(MobileTheme.Space.xl)
                    .frame(maxWidth: 480, alignment: .leading)
                    .background(MobileTheme.surfaceElevated(for: colorScheme), in: cardShape)
                    .overlay(cardShape.strokeBorder(strokeColor, lineWidth: strokeWidth))
                }
                .padding(.horizontal, MobileTheme.Space.lg)
                .padding(.vertical, MobileTheme.Space.xxl)
                .frame(maxWidth: .infinity, minHeight: 460, alignment: .center)
            }
        }
        .onDisappear {
            copyFeedbackResetTask?.cancel()
            copyFeedbackResetTask = nil
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: MobileTheme.Space.md) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(MobileTheme.warning(for: colorScheme))
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text("无法打开素材库")
                    .font(MobileTheme.text(.title, weight: .semibold))
                    .foregroundStyle(.primary)

                Text("Charkle 未能打开本地素材库。为避免新增内容丢失，已暂停进入主界面。")
                    .font(MobileTheme.text(.body))
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var reasonSection: some View {
        let shape = RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            Text("可能原因")
                .font(MobileTheme.text(.caption, weight: .semibold))
                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))

            Text(failure.detail)
                .font(MobileTheme.text(.body, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MobileTheme.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MobileTheme.surfaceSubtle(for: colorScheme), in: shape)
    }

    private func blockedOpenNoticeBanner(_ notice: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
        return HStack(alignment: .top, spacing: MobileTheme.Space.sm) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MobileTheme.warning(for: colorScheme))
                .padding(.top, 1)

            Text(notice)
                .font(MobileTheme.text(.caption, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MobileTheme.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MobileTheme.warning(for: colorScheme).opacity(0.10), in: shape)
        .overlay(shape.strokeBorder(MobileTheme.warning(for: colorScheme).opacity(0.24), lineWidth: MobileTheme.hairlineWidth))
    }

    private var locationSection: some View {
        let shape = RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: MobileTheme.Space.sm) {
                Text("素材库位置")
                    .font(MobileTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                Text(failure.storageKindLabel)
                    .font(MobileTheme.text(.caption, weight: .medium))
                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                Spacer(minLength: 0)
            }

            Text(failure.databaseURL.path)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, MobileTheme.Space.md)
                .padding(.vertical, 10)
                .background(MobileTheme.surfaceSubtle(for: colorScheme), in: shape)
        }
    }

    private var technicalDetailsSection: some View {
        let shape = RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                MobileHaptics.light()
                withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
                    isTechnicalDetailsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                        .rotationEffect(.degrees(isTechnicalDetailsExpanded ? 90 : 0))
                        .frame(width: 14, height: 14)

                    Text("技术详情")
                        .font(MobileTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, MobileTheme.Space.md)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isTechnicalDetailsExpanded {
                Rectangle()
                    .fill(MobileTheme.hairline(for: colorScheme))
                    .frame(height: MobileTheme.hairlineWidth)
                    .padding(.horizontal, MobileTheme.Space.md)

                ScrollView(.vertical, showsIndicators: true) {
                    Text(failure.technicalDetails)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(MobileTheme.Space.md)
            }
        }
        .background(MobileTheme.surfaceSubtle(for: colorScheme), in: shape)
    }

    private var actionButtonsSection: some View {
        VStack(spacing: MobileTheme.Space.sm) {
            Button {
                onRetry()
            } label: {
                HStack(spacing: MobileTheme.Space.sm) {
                    if isRetrying {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(isRetrying ? "正在重试…" : "重试")
                }
            }
            .buttonStyle(MobileButtonStyle(.accent, size: .md, fullWidth: true, cornerRadius: MobileTheme.Radius.cardOuter))
            .disabled(isRetrying)

            Button {
                copyDiagnosticsToPasteboard()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: didCopyDiagnostics ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 13, weight: .semibold))
                    Text(didCopyDiagnostics ? "已复制路径与错误信息" : "复制路径与错误信息")
                }
            }
            .buttonStyle(MobileButtonStyle(.standard, size: .md, fullWidth: true, cornerRadius: MobileTheme.Radius.cardOuter))
            .disabled(isRetrying)
        }
    }

    private func copyDiagnosticsToPasteboard() {
        UIPasteboard.general.string = failure.diagnosticCopyText()
        MobileHaptics.light()
        withAnimation(MobileMotion.accessible(MobileMotion.hoverPress, reduced: reduceMotion)) {
            didCopyDiagnostics = true
        }
        copyFeedbackResetTask?.cancel()
        copyFeedbackResetTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(MobileMotion.accessible(MobileMotion.exitSm, reduced: reduceMotion)) {
                didCopyDiagnostics = false
            }
        }
    }
}
