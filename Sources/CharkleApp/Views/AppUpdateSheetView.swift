import AppKit
import CharkleCore
import SwiftUI
import Textual

/// Native macOS In-App Update modal sheet powered by GitHub Releases.
/// Uses `CharkleTheme`, `CharkleButtonStyle`, `CharkleHairlineDivider`, and `Textual`
/// (`StructuredText(markdown:)`) with strict Light/Dark, dual accent, and accessibility parity.
public struct AppUpdateSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let appUpdater: AppUpdateStore
    public let onPrepareQuitForUpdate: () -> Void

    public init(
        appUpdater: AppUpdateStore,
        onPrepareQuitForUpdate: @escaping () -> Void = {}
    ) {
        self.appUpdater = appUpdater
        self.onPrepareQuitForUpdate = onPrepareQuitForUpdate
    }

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    private var hasReleaseDetails: Bool {
        appUpdater.activeUpdate != nil
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerSection

            CharkleHairlineDivider()

            bodySection

            CharkleHairlineDivider()

            footerSection
        }
        .frame(width: 520)
        .frame(height: hasReleaseDetails ? 500 : 270)
        .background(CharkleTheme.galleryGround(for: colorScheme))
        .animation(
            CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion),
            value: hasReleaseDetails
        )
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 14) {
            appIconView

            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle)
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                    .foregroundStyle(.primary)

                headerSubtitleView
            }

            Spacer(minLength: 8)

            if !isInstalling {
                Button {
                    closeSheet()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.charkle(.subtle, size: .icon, iconDimension: 28))
                .help("关闭")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(CharkleTheme.surfaceElevated(for: colorScheme))
    }

    @ViewBuilder
    private var appIconView: some View {
        if let icon = CharkleAppIconManager.shared.previewImage(for: CharkleAppIconManager.shared.currentVariant) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous))
        } else {
            CharkleBrandMark(size: 38)
                .frame(width: 44, height: 44)
        }
    }

    private var headerTitle: String {
        switch appUpdater.state {
        case .idle, .checking:
            return "检查更新"
        case .upToDate:
            return "已是最新版本"
        case .available:
            return "发现新版本"
        case .downloading:
            return "正在下载"
        case .verifying:
            return "正在校验"
        case .readyToInstall:
            return "准备安装"
        case .installing:
            return "正在安装"
        case .manualInstallRequired:
            return "手动安装"
        case .failed:
            return "更新失败"
        }
    }

    @ViewBuilder
    private var headerSubtitleView: some View {
        if let update = appUpdater.activeUpdate {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Text("v\(appUpdater.currentVersion.description)")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))

                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))

                    Text(update.tagName)
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(activeAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            CharkleTheme.accentSoft(for: colorScheme, source: accentSource),
                            in: Capsule(style: .continuous)
                        )
                }

                if update.assetSizeBytes > 0 {
                    Text(Self.formatBytes(update.assetSizeBytes))
                        .font(CharkleTheme.text(.caption))
                        .monospacedDigit()
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                }

                if let publishedAt = update.publishedAt {
                    Text(Self.formatReleaseDate(publishedAt))
                        .font(CharkleTheme.text(.caption))
                        .monospacedDigit()
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                }
            }
        } else {
            Text("当前版本 v\(appUpdater.currentVersion.description) (\(appUpdater.currentBuildNumber))")
                .font(CharkleTheme.text(.caption, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
        }
    }

    // MARK: - Body

    @ViewBuilder
    private var bodySection: some View {
        if let update = appUpdater.activeUpdate {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("更新说明")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                    Spacer()
                    Text(update.assetName)
                        .font(CharkleTheme.text(.caption, design: .monospaced))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                        .lineLimit(1)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)

                ScrollView(.vertical) {
                    releaseNotesView(for: update)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                        .charkleCleanScrollbars(hidden: false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if shouldShowProgressBanner {
                    CharkleHairlineDivider()
                    statusStripView
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(CharkleTheme.surfaceElevated(for: colorScheme))
                }
            }
        } else {
            compactStatusBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
        }
    }

    @ViewBuilder
    private func releaseNotesView(for update: AppReleaseUpdate) -> some View {
        let trimmed = update.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Text("暂无更新说明")
                .font(CharkleTheme.text(.body))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } else {
            StructuredText(markdown: trimmed, baseURL: update.releasePageURL)
                .font(CharkleTheme.text(.body))
                .textual.structuredTextStyle(.gitHub)
                .textual.inlineStyle(Self.markdownInlineStyle)
                .textual.overflowMode(.scroll)
                .textual.textSelection(.enabled)
                .environment(\.openURL, Self.safeExternalOpenURLAction)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var shouldShowProgressBanner: Bool {
        switch appUpdater.state {
        case .downloading, .verifying, .readyToInstall, .installing, .manualInstallRequired:
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private var statusStripView: some View {
        switch appUpdater.state {
        case .downloading(_, let progress, let downloadedBytes, let totalBytes):
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text("正在下载…")
                        .font(CharkleTheme.text(.body, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(Self.downloadCounterText(downloaded: downloadedBytes, total: totalBytes, progress: progress))
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                }
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(activeAccent)
            }

        case .verifying:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在校验安装包…")
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
            }

        case .readyToInstall:
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(CharkleTheme.positive(for: colorScheme))
                Text("安装包已就绪，重启后生效")
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(CharkleTheme.positive(for: colorScheme))
                Spacer(minLength: 0)
            }

        case .installing:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在安装并重启…")
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
            }

        case .manualInstallRequired(_, let dmgURL):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(CharkleTheme.warning(for: colorScheme))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(appUpdater.manualInstallReason ?? "请打开安装包手动完成安装")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(dmgURL.lastPathComponent)
                        .font(CharkleTheme.text(.caption, design: .monospaced))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                }
                Spacer(minLength: 0)
            }

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var compactStatusBody: some View {
        switch appUpdater.state {
        case .idle, .checking:
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                Text("正在检查更新…")
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
            }

        case .upToDate(let checkedAt):
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(CharkleTheme.positive(for: colorScheme))
                Text("已是最新版本")
                    .font(CharkleTheme.text(.body, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("上次检查：\(SettingsHelpers.relativeTimeText(checkedAt))")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
            }

        case .failed(let message):
            VStack(spacing: 9) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(CharkleTheme.warning(for: colorScheme))
                Text(message)
                    .font(CharkleTheme.text(.body, weight: .medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

        default:
            EmptyView()
        }
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 8) {
            leadingFooterControls

            Spacer(minLength: 8)

            trailingFooterControls
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(
            reduceTransparency
                ? CharkleTheme.surfaceElevated(for: colorScheme)
                : CharkleTheme.inspectorBackground(for: colorScheme)
        )
    }

    @ViewBuilder
    private var leadingFooterControls: some View {
        switch appUpdater.state {
        case .available(let update):
            Button("跳过此版本") {
                appUpdater.skipVersion(update.version)
            }
            .buttonStyle(.charkle(.subtle, size: .sm))

            Button {
                appUpdater.openReleasePage()
            } label: {
                HStack(spacing: 4) {
                    Text("GitHub")
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.charkle(.subtle, size: .sm))

        case .upToDate, .failed, .readyToInstall, .manualInstallRequired:
            Button {
                appUpdater.openReleasePage()
            } label: {
                HStack(spacing: 4) {
                    Text("GitHub")
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(.charkle(.subtle, size: .sm))

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var trailingFooterControls: some View {
        switch appUpdater.state {
        case .idle, .checking:
            Button("关闭") {
                closeSheet()
            }
            .buttonStyle(.charkle(.standard, size: .sm))
            .keyboardShortcut(.cancelAction)

        case .upToDate:
            Button("重新检查") {
                appUpdater.checkForUpdatesManually(presentSheet: true)
            }
            .buttonStyle(.charkle(.standard, size: .sm))

            Button("完成") {
                closeSheet()
            }
            .buttonStyle(.charkle(.accent, size: .sm))
            .keyboardShortcut(.defaultAction)

        case .available:
            Button("稍后") {
                closeSheet()
            }
            .buttonStyle(.charkle(.standard, size: .sm))
            .keyboardShortcut(.cancelAction)

            Button {
                appUpdater.downloadAndPrepareUpdate()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12))
                    Text("下载更新")
                }
            }
            .buttonStyle(.charkle(.accent, size: .sm))
            .keyboardShortcut(.defaultAction)

        case .downloading:
            Button("取消") {
                appUpdater.cancelDownload()
            }
            .buttonStyle(.charkle(.standard, size: .sm))
            .keyboardShortcut(.cancelAction)

        case .verifying:
            Button("取消") {
                appUpdater.cancelDownload()
            }
            .buttonStyle(.charkle(.standard, size: .sm))

            Button("校验中…") {}
                .buttonStyle(.charkle(.accent, size: .sm))
                .disabled(true)

        case .readyToInstall:
            Button("稍后") {
                closeSheet()
            }
            .buttonStyle(.charkle(.standard, size: .sm))
            .keyboardShortcut(.cancelAction)

            Button {
                CharkleRuntime.shared.guardLeavingActiveMoodboardIfNeeded(
                    onPromptWillShow: {
                        appUpdater.isUpdateSheetPresented = false
                    },
                    onProceed: {
                        appUpdater.installAndRelaunch(beforeTerminate: onPrepareQuitForUpdate)
                    }
                )
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("安装并重启")
                }
            }
            .buttonStyle(.charkle(.accent, size: .sm))
            .keyboardShortcut(.defaultAction)

        case .installing:
            Button("安装中…") {}
                .buttonStyle(.charkle(.accent, size: .sm))
                .disabled(true)

        case .manualInstallRequired:
            Button("访达显示") {
                appUpdater.revealDownloadedDMG()
            }
            .buttonStyle(.charkle(.standard, size: .sm))

            Button("打开安装包") {
                appUpdater.openDownloadedDMG()
            }
            .buttonStyle(.charkle(.accent, size: .sm))
            .keyboardShortcut(.defaultAction)

        case .failed:
            Button("关闭") {
                closeSheet()
            }
            .buttonStyle(.charkle(.standard, size: .sm))
            .keyboardShortcut(.cancelAction)

            Button("重试") {
                appUpdater.checkForUpdatesManually(presentSheet: true)
            }
            .buttonStyle(.charkle(.accent, size: .sm))
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Helpers

    private var isInstalling: Bool {
        if case .installing = appUpdater.state { return true }
        return false
    }

    private func closeSheet() {
        appUpdater.isUpdateSheetPresented = false
        dismiss()
    }

    private static let markdownInlineStyle: InlineStyle = InlineStyle()
        .code(
            .monospaced,
            .fontScale(0.86),
            .backgroundColor(
                DynamicColor(
                    light: Color.black.opacity(0.055),
                    dark: Color.white.opacity(0.09)
                )
            )
        )
        .strong(.fontWeight(.semibold))
        .link(
            .foregroundColor(
                DynamicColor(
                    light: Color(charkleHex: CharkleTheme.studioAccentLightHex),
                    dark: Color(charkleHex: CharkleTheme.studioAccentDarkHex)
                )
            )
        )

    private static var safeExternalOpenURLAction: OpenURLAction {
        OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return .discarded
            }
            NSWorkspace.shared.open(url)
            return .handled
        }
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useKB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        return formatter
    }()

    private static let releaseDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func formatBytes(_ bytes: Int64) -> String {
        byteFormatter.string(fromByteCount: max(0, bytes))
    }

    private static func downloadCounterText(downloaded: Int64, total: Int64, progress: Double) -> String {
        let percent = Int((min(1.0, max(0.0, progress)) * 100).rounded())
        let downloadedText = formatBytes(downloaded)
        if total > 0 {
            return "\(downloadedText) / \(formatBytes(total))（\(percent)%）"
        }
        return "\(downloadedText)（\(percent)%）"
    }

    private static func formatReleaseDate(_ date: Date) -> String {
        releaseDateFormatter.string(from: date)
    }
}
