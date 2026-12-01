import AppKit
import CharkleCore
import SwiftUI

/// High-resolution video format selector and in-place bookmark download modal.
/// Probes available qualities (Bilibili API / YouTube `yt-dlp` / Douyin / direct stream), surfaces
/// platform login & managed toolchain readiness inline, and binds the downloaded video directly
/// onto the existing bookmark asset while keeping UUID, folder, tags, notes, cover, and clips intact.
public struct VideoDownloadModal: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.dismiss) private var dismiss

    public let asset: AssetRecord
    public let library: LibraryStore
    public let syncAndAI: SyncAndAIStore
    public let coordinator: AppCoordinatorStore
    public let onBound: (AssetRecord) -> Void

    @State private var probeResult: VideoDownloadProbeResult? = nil
    @State private var selectedOptionID: String? = nil
    @State private var storagePolicy: VideoBookmarkStoragePolicy = .temporaryCache
    @State private var isProbing: Bool = true
    /// Monotonic probe generation: a slower, older probe response never overwrites a newer one.
    @State private var probeGeneration: Int = 0
    @State private var isDownloading: Bool = false
    @State private var errorMessage: String? = nil
    @State private var loginPlatformSheet: VideoAuthPlatform? = nil

    public init(
        asset: AssetRecord,
        library: LibraryStore,
        syncAndAI: SyncAndAIStore,
        coordinator: AppCoordinatorStore,
        onBound: @escaping (AssetRecord) -> Void
    ) {
        self.asset = asset
        self.library = library
        self.syncAndAI = syncAndAI
        self.coordinator = coordinator
        self.onBound = onBound
    }

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    private var accentSoft: Color {
        CharkleTheme.accentSoft(for: colorScheme, source: accentSource)
    }

    private var accentBorder: Color {
        CharkleTheme.accentBorder(for: colorScheme, source: accentSource)
    }

    private var selectedOption: VideoQualityOption? {
        guard let options = probeResult?.options else { return nil }
        if let id = selectedOptionID, let match = options.first(where: { $0.id == id }) {
            return match
        }
        return options.first
    }

    private var detectedAuthPlatform: VideoAuthPlatform? {
        probeResult?.platform ?? asset.externalWebURL.flatMap(VideoAuthPlatform.detect(from:))
    }

    private var platformAuthStatus: VideoPlatformAccountStatus? {
        guard let platform = detectedAuthPlatform else { return nil }
        return syncAndAI.videoAuthStatuses.first(where: { $0.platform == platform })
    }

    private func disabledReason(for option: VideoQualityOption) -> String? {
        let status = platformAuthStatus
        if option.requiresLogin && status?.signedIn != true {
            return "需先登录 \(detectedAuthPlatform?.displayName ?? "平台") 账号解锁"
        }
        if option.requiresVIP && status?.isVIP != true {
            return "该清晰度需要大会员权益"
        }
        return nil
    }

    private func isOptionSelectable(_ option: VideoQualityOption) -> Bool {
        disabledReason(for: option) == nil
    }

    private var needsToolchainInstall: Bool {
        let tools = syncAndAI.videoToolchainStatus
        if let opt = selectedOption {
            if opt.requiresYtDlp && !tools.ytDlpInstalled { return true }
            if opt.requiresFFmpeg && !tools.ffmpegInstalled { return true }
        }
        return (probeResult?.options.isEmpty ?? false)
            && detectedAuthPlatform == .youtube
            && !tools.ytDlpInstalled
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(activeAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("下载视频到本地")
                        .font(CharkleTheme.text(.headline, weight: .semibold))
                    Text(asset.title)
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 10)
                Button {
                    Task { await runProbe() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .accessibilityLabel("重新探测清晰度")
                .buttonStyle(SettingsSecondaryButtonStyle())
                .disabled(isProbing || isDownloading)
                .charkleTooltip("重新探测清晰度", group: "video-dl", edge: .bottom)
            }

            // Platform auth & toolchain readiness strip
            if let platform = detectedAuthPlatform {
                authStatusStrip(for: platform)
            }

            if needsToolchainInstall {
                toolchainInstallBanner
            }

            // Quality options list
            Group {
                if isProbing {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在探测可用清晰度与流格式…")
                            .font(CharkleTheme.text(.body))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 148, alignment: .center)
                    .background(
                        SettingsPalette.subtleFill(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                    )
                } else if let result = probeResult, !result.options.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("选择清晰度")
                                .font(CharkleTheme.text(.caption, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let note = result.note, !note.isEmpty {
                                Text(note)
                                    .font(CharkleTheme.text(.caption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        ScrollView(.vertical) {
                            VStack(spacing: 6) {
                                ForEach(result.options) { option in
                                    qualityOptionRow(option)
                                }
                            }
                            .padding(2)
                        }
                        .frame(maxHeight: 210)
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                        Text(probeResult?.note ?? "未探测到可选清晰度列表，将尝试使用默认下载路径")
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(
                        SettingsPalette.subtleFill(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                    )
                }
            }

            // Storage policy picker
            VStack(alignment: .leading, spacing: 6) {
                Text("本地保留方式")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                CharkleSegmentedControl(
                    selection: $storagePolicy,
                    options: [VideoBookmarkStoragePolicy.temporaryCache, VideoBookmarkStoragePolicy.pinOffline],
                    size: .regular,
                    fullWidth: true,
                    title: { policy in
                        policy == .temporaryCache ? "临时缓存（空间不足可自动回收）" : "离线保留（不自动清理）"
                    }
                )
                Text("视频将原位绑定到当前书签素材，保留全部标签、笔记、封面与片段标注，随时可释放回在线书签。")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.orange.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                )
            }

            HStack {
                Button("取消") {
                    dismiss()
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(isDownloading)

                Spacer()

                Button {
                    Task { await startDownload() }
                } label: {
                    HStack(spacing: 6) {
                        if isDownloading {
                            ProgressView().controlSize(.mini)
                        }
                        Text(isDownloading ? "正在下载并绑定…" : "下载并绑定")
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .disabled(isProbing || isDownloading || needsToolchainInstall || (selectedOption.map { !isOptionSelectable($0) } ?? false))
            }
        }
        .padding(20)
        .frame(width: 540)
        .task {
            await syncAndAI.refreshVideoManagementState()
            await runProbe()
        }
        .sheet(item: $loginPlatformSheet) { platform in
            VideoPlatformLoginSheet(platform: platform, syncAndAI: syncAndAI) { _ in
                Task {
                    await syncAndAI.refreshVideoManagementState()
                    await runProbe()
                }
            }
        }
    }

    @ViewBuilder
    private func authStatusStrip(for platform: VideoAuthPlatform) -> some View {
        let status = platformAuthStatus
        let signedIn = status?.signedIn == true
        HStack(spacing: 8) {
            Image(systemName: signedIn ? "checkmark.seal.fill" : "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 13))
                .foregroundStyle(signedIn ? SettingsPalette.positiveInk(for: colorScheme) : .secondary)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(platform.displayName)
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                    if let label = status?.displayName, !label.isEmpty {
                        Text(label)
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(signedIn ? "已登录" : "未登录（部分高画质受限）")
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                    }
                    if status?.isVIP == true {
                        Text(status?.vipLabel ?? "大会员")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(activeAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(accentSoft, in: Capsule(style: .continuous))
                    }
                }
            }

            Spacer(minLength: 8)

            Button(signedIn ? "重新登录" : "登录解锁高画质") {
                loginPlatformSheet = platform
            }
            .buttonStyle(SettingsSecondaryButtonStyle())
            .disabled(isDownloading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            SettingsPalette.subtleFill(for: colorScheme),
            in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
        )
    }

    private var toolchainInstallBanner: some View {
        let tools = syncAndAI.videoToolchainStatus
        let needYt = !tools.ytDlpInstalled
        let needFF = !tools.ffmpegInstalled
        let missingText: String = {
            var parts: [String] = []
            if needYt { parts.append("yt-dlp") }
            if needFF { parts.append("FFmpeg") }
            return parts.joined(separator: " / ")
        }()
        return HStack(spacing: 10) {
            Image(systemName: "wrench.and.screwdriver")
                .font(.system(size: 13))
                .foregroundStyle(activeAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text("需要安装 \(missingText)")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                Text("将从官方 GitHub Releases HTTPS 下载并完成 SHA-256 校验")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                Task {
                    if await syncAndAI.installVideoToolchain(installYtDlp: needYt, installFFmpeg: needFF) != nil {
                        await runProbe()
                    } else {
                        errorMessage = syncAndAI.errorMessage
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if syncAndAI.isInstallingVideoToolchain {
                        ProgressView().controlSize(.mini)
                    }
                    Text(syncAndAI.isInstallingVideoToolchain ? "安装中…" : "安装工具链")
                }
            }
            .buttonStyle(SettingsPrimaryButtonStyle())
            .disabled(syncAndAI.isInstallingVideoToolchain || isDownloading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            accentSoft,
            in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)
                .strokeBorder(accentBorder, lineWidth: CharkleTheme.hairlineWidth)
        )
    }

    private func qualityOptionRow(_ option: VideoQualityOption) -> some View {
        let isSelected = selectedOption?.id == option.id
        let selectable = isOptionSelectable(option)
        let reason = disabledReason(for: option)
        let shape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)

        return Button {
            selectedOptionID = option.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? activeAccent : Color.secondary.opacity(0.6))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(option.label)
                            .font(CharkleTheme.text(.body, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(selectable ? .primary : .secondary)
                        if let codec = option.codec, !codec.isEmpty {
                            optionBadge(codec)
                        }
                        if option.requiresLogin {
                            optionBadge("需登录", warning: true)
                        }
                        if option.requiresVIP {
                            optionBadge("大会员", warning: true)
                        }
                        if option.requiresYtDlp {
                            optionBadge("yt-dlp")
                        }
                        if option.requiresFFmpeg {
                            optionBadge("FFmpeg")
                        }
                    }
                    if let reason, !reason.isEmpty {
                        Text(reason)
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.orange)
                    } else if !option.detail.isEmpty {
                        Text(option.detail)
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                if let bytes = option.estimatedBytes, bytes > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isSelected ? accentSoft : SettingsPalette.subtleFill(for: colorScheme),
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    isSelected ? accentBorder : Color.clear,
                    lineWidth: CharkleTheme.hairlineWidth
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(isDownloading)
    }

    private func optionBadge(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(CharkleTheme.text(.caption, weight: .medium))
            .foregroundStyle(warning ? Color.orange : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                warning ? Color.orange.opacity(0.14) : Color.primary.opacity(0.06),
                in: Capsule(style: .continuous)
            )
    }

    private func runProbe() async {
        probeGeneration += 1
        let generation = probeGeneration
        isProbing = true
        errorMessage = nil
        // A new probe supersedes the old options: never let a stale choice be downloaded after it fails.
        probeResult = nil
        selectedOptionID = nil
        defer {
            if generation == probeGeneration { isProbing = false }
        }
        do {
            let result = try await library.probeBookmarkVideoDownloadOptions(assetID: asset.id)
            guard generation == probeGeneration else { return }
            probeResult = result
            if let rec = result.recommendedOptionID,
               result.options.contains(where: { $0.id == rec }) {
                selectedOptionID = rec
            } else if let firstSelectable = result.options.first(where: { isOptionSelectable($0) }) {
                selectedOptionID = firstSelectable.id
            } else {
                selectedOptionID = result.options.first?.id
            }
        } catch {
            guard generation == probeGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func startDownload() async {
        guard !isDownloading else { return }
        isDownloading = true
        errorMessage = nil
        defer { isDownloading = false }
        do {
            let updated = try await library.downloadAndBindBookmarkVideo(
                assetID: asset.id,
                option: selectedOption,
                storagePolicy: storagePolicy
            )
            await syncAndAI.refreshVideoManagementState()
            coordinator.showToast(
                storagePolicy == .pinOffline ? "已下载并离线保留视频" : "已下载到本地缓存，支持原位播放与片段标注",
                icon: "checkmark.circle.fill",
                tone: .success
            )
            onBound(updated)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
