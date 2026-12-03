import AppKit
import CharkleCore
import SwiftUI

/// Blocking macOS recovery view displayed when the real SQLite library fails to open (R2 / D1 / D5 / C6).
/// Prevents entering the main workspace or performing any temporary in-memory writes until the library
/// opens cleanly on retry.
public struct LibraryRecoveryView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let failure: LibraryStartupFailure
    public let isRetrying: Bool
    public let onRetry: () -> Void
    public let onRevealLocation: () -> Void
    public let onQuit: () -> Void

    @State private var showTechnicalDetails: Bool = false
    @State private var copiedPath: Bool = false
    @State private var copiedError: Bool = false

    public init(
        failure: LibraryStartupFailure,
        isRetrying: Bool,
        onRetry: @escaping () -> Void,
        onRevealLocation: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.failure = failure
        self.isRetrying = isRetrying
        self.onRetry = onRetry
        self.onRevealLocation = onRevealLocation
        self.onQuit = onQuit
    }

    public var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
        let cardStrokeWidth: CGFloat = reduceTransparency ? 1.0 : CharkleTheme.hairlineWidth
        let cardStrokeColor: Color = reduceTransparency
            ? (colorScheme == .dark ? Color.white.opacity(0.22) : Color.black.opacity(0.18))
            : CharkleTheme.hairline(for: colorScheme)

        ZStack(alignment: .top) {
            CharkleTheme.galleryGround(for: colorScheme)
                .ignoresSafeArea(.all)

            // Hidden-titlebar drag area reserving leading clearance for macOS traffic lights.
            HStack(spacing: 0) {
                Spacer().frame(width: 88)
                CharkleWindowDragArea()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 38)
            .ignoresSafeArea(.container, edges: .top)

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 18) {
                        headerSection
                        reasonSection
                        locationSection
                        CharkleHairlineDivider()
                        actionRow
                    }
                    .padding(24)
                    .frame(maxWidth: 480, alignment: .leading)
                    .background(CharkleTheme.surfaceElevated(for: colorScheme), in: cardShape)
                    .overlay(cardShape.strokeBorder(cardStrokeColor, lineWidth: cardStrokeWidth))
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.08),
                        radius: reduceTransparency ? 0 : 20,
                        y: reduceTransparency ? 0 : 8
                    )
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 52)
                .frame(maxWidth: .infinity, minHeight: 520, alignment: .center)
            }
            .scrollIndicators(.hidden)
        }
        .background(CharkleWindowChromeBridge())
        .ignoresSafeArea(.all)
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(CharkleTheme.warning(for: colorScheme))
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text("无法打开素材库")
                    .font(CharkleTheme.text(.title, weight: .semibold))
                    .foregroundStyle(.primary)

                Text("Charkle 未能读取或写入素材库文件。为避免新增内容丢失，已暂停进入主界面。")
                    .font(CharkleTheme.text(.body))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var reasonSection: some View {
        let blockShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(failure.summary)
                .font(CharkleTheme.text(.body, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            CharkleDisclosureGroup(
                isExpanded: $showTechnicalDetails,
                headerVerticalPadding: 4,
                headerHorizontalPadding: 6,
                negativeHorizontalBleed: 6,
                showsTopDivider: true
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView(.vertical) {
                        Text(failure.rawErrorMessage)
                            .font(CharkleTheme.text(.caption, design: .monospaced))
                            .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 112)

                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            copyToPasteboard(failure.rawErrorMessage)
                            withAnimation(CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion)) {
                                copiedError = true
                            }
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.8))
                                copiedError = false
                            }
                        } label: {
                            Label(
                                copiedError ? "已复制" : "复制技术详情",
                                systemImage: copiedError ? "checkmark" : "doc.on.doc"
                            )
                        }
                        .buttonStyle(.charkle(.subtle, size: .xs))
                    }
                }
                .padding(.top, 6)
            } label: {
                Text("技术详情")
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CharkleTheme.surfaceSubtle(for: colorScheme), in: blockShape)
    }

    private var locationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("素材库位置")
                .font(CharkleTheme.text(.caption, weight: .semibold))
                .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))

            HStack(alignment: .center, spacing: 8) {
                Text(failure.libraryDirectory.path)
                    .font(CharkleTheme.text(.caption, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    copyToPasteboard(failure.libraryDirectory.path)
                    withAnimation(CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion)) {
                        copiedPath = true
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.8))
                        copiedPath = false
                    }
                } label: {
                    Image(systemName: copiedPath ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.charkle(.subtle, size: .icon, iconDimension: 26))
                .help(copiedPath ? "已复制路径" : "复制路径")
                .accessibilityLabel(copiedPath ? "已复制路径" : "复制路径")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                CharkleTheme.surfaceSubtle(for: colorScheme),
                in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
            )
        }
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                onRetry()
            } label: {
                HStack(spacing: 6) {
                    if isRetrying {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isRetrying ? "正在重试…" : "重试")
                }
            }
            .buttonStyle(.charkle(.accent, size: .md))
            .keyboardShortcut(.defaultAction)
            .disabled(isRetrying)

            Button("打开所在位置") {
                onRevealLocation()
            }
            .buttonStyle(.charkle(.standard, size: .md))
            .disabled(isRetrying)

            Spacer(minLength: 0)

            Button("退出") {
                onQuit()
            }
            .buttonStyle(.charkle(.subtle, size: .md))
        }
    }

    private func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}
