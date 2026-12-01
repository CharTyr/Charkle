import CharkleCore
import SwiftUI

/// Probes the qualities this device can download and play natively (single-file MP4 / MOV / M4V), shows the
/// platform sign-in state inline (sign in, then re-probe automatically), and downloads the chosen quality
/// back onto the bookmark as a temporary cache or kept offline. A monotonic probe generation drops slower,
/// older probe results.
struct MobileVideoDownloadSheet: View {
    @Bindable var store: MobileAppStore
    let asset: AssetRecord

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource

    @State private var probeResult: VideoDownloadProbeResult?
    @State private var probeError: String?
    @State private var isProbing = true
    @State private var probeGeneration = 0
    @State private var selectedOptionID: String?
    @State private var storagePolicy: VideoBookmarkStoragePolicy = .temporaryCache
    @State private var isDownloading = false
    @State private var downloadError: String?
    @State private var loginPlatform: VideoAuthPlatform?

    private var accent: Color {
        MobileTheme.accent(for: colorScheme, source: accentSource)
    }

    private var platform: VideoAuthPlatform? {
        probeResult?.platform ?? asset.externalWebURL.flatMap(VideoAuthPlatform.detect(from:))
    }

    /// Only qualities iOS can download and play without desktop tools.
    private var options: [VideoQualityOption] {
        (probeResult?.options ?? []).filter(\.isNativelyDownloadableAndPlayableOnIOS)
    }

    private func disabledReason(for option: VideoQualityOption) -> String? {
        let status = platform.map { store.videoAuthStatus(for: $0) }
        if option.requiresLogin && status?.signedIn != true {
            return "登录 \(platform?.displayName ?? "平台") 账号后解锁"
        }
        if option.requiresVIP && status?.isVIP != true {
            return "该清晰度需要大会员"
        }
        return nil
    }

    private var selectedOption: VideoQualityOption? {
        let selectable = options.filter { disabledReason(for: $0) == nil }
        if let id = selectedOptionID, let match = selectable.first(where: { $0.id == id }) {
            return match
        }
        if let recommended = probeResult?.recommendedOptionID,
           let match = selectable.first(where: { $0.id == recommended }) {
            return match
        }
        return selectable.first
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(asset.title)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(2)
                        if let label = probeResult?.platformLabel {
                            Text(label)
                                .font(.system(size: 12.5))
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        }
                    }
                }

                if let platform {
                    let status = store.videoAuthStatus(for: platform)
                    Section {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(status.signedIn ? MobileTheme.positive(for: colorScheme) : MobileTheme.tertiaryInk(for: colorScheme))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(platform.displayName)
                                    .font(.system(size: 14, weight: .medium))
                                Text(status.mobileSummary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 6)
                            Button(status.signedIn ? "重新登录" : "登录") {
                                loginPlatform = platform
                            }
                            .font(.system(size: 13.5, weight: .semibold))
                            .disabled(isDownloading)
                        }
                    } header: {
                        Text("账号")
                    }
                }

                Section {
                    if isProbing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在探测可下载的画质…")
                                .font(.system(size: 13.5))
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        }
                    } else if let probeError {
                        Label(probeError, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13))
                            .foregroundStyle(MobileTheme.warning(for: colorScheme))
                    } else if options.isEmpty {
                        Text(probeResult?.note ?? "该视频暂未提供可在此设备直接下载的格式。")
                            .font(.system(size: 13))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    } else {
                        ForEach(options) { option in
                            optionRow(option)
                        }
                    }
                } header: {
                    Text("画质")
                } footer: {
                    if !isProbing, !options.isEmpty, let note = probeResult?.note {
                        Text(note)
                    } else {
                        Text("这里只列出此设备能直接下载并播放的 MP4、MOV 或 M4V。")
                    }
                }

                Section {
                    Picker("保存方式", selection: $storagePolicy) {
                        Text("临时缓存（自动回收）").tag(VideoBookmarkStoragePolicy.temporaryCache)
                        Text("离线保留").tag(VideoBookmarkStoragePolicy.pinOffline)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("保存方式")
                } footer: {
                    Text(storagePolicy == .temporaryCache
                         ? "空间不足时会自动回收，书签恢复在线播放，标签、备注与片段都会保留。"
                         : "离线保留的视频不会被自动回收，可在设置中手动释放。")
                }

                if let downloadError {
                    Section {
                        Label(downloadError, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13))
                            .foregroundStyle(MobileTheme.destructive(for: colorScheme))
                    }
                }
            }
            .navigationTitle("下载视频到本地")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isDownloading)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await runProbe() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isProbing || isDownloading)
                    .accessibilityLabel("重新探测画质")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task { await download() }
                } label: {
                    HStack(spacing: 6) {
                        if isDownloading {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                        Text(isDownloading ? "正在下载…" : "下载并绑定到本地")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(MobileButtonStyle(.accent, size: .md, fullWidth: true))
                .disabled(isDownloading || isProbing || selectedOption == nil)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .interactiveDismissDisabled(isDownloading)
        .task { await runProbe() }
        .sheet(item: $loginPlatform) { platform in
            MobileVideoPlatformLoginSheet(store: store, platform: platform) { _ in
                Task { await runProbe() }
            }
        }
    }

    private func optionRow(_ option: VideoQualityOption) -> some View {
        let reason = disabledReason(for: option)
        let isSelected = reason == nil && selectedOption?.id == option.id
        return Button {
            guard reason == nil else { return }
            MobileHaptics.light()
            selectedOptionID = option.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: reason != nil ? "lock.fill" : (isSelected ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(reason != nil ? MobileTheme.tertiaryInk(for: colorScheme) : (isSelected ? accent : MobileTheme.tertiaryInk(for: colorScheme)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(reason == nil ? .primary : MobileTheme.secondaryInk(for: colorScheme))
                    Text(reason ?? optionDetail(option))
                        .font(.system(size: 12))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if let bytes = option.estimatedBytes, bytes > 0 {
                    Text("约 \(MobileFormatters.byteCount(bytes))")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDownloading)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func optionDetail(_ option: VideoQualityOption) -> String {
        var parts: [String] = []
        if !option.detail.isEmpty { parts.append(option.detail) }
        if let codec = option.codec, !codec.isEmpty { parts.append(codec) }
        if let fps = option.fps, fps > 0 { parts.append("\(fps) fps") }
        return parts.isEmpty ? option.container.uppercased() : parts.joined(separator: " / ")
    }

    private func runProbe() async {
        probeGeneration += 1
        let generation = probeGeneration
        isProbing = true
        probeError = nil
        downloadError = nil
        await store.refreshVideoAuthStatuses()
        do {
            let result = try await store.probeBookmarkVideoDownloadOptions(assetID: asset.id)
            guard generation == probeGeneration else { return }
            probeResult = result
            if let current = selectedOptionID, !result.options.contains(where: { $0.id == current }) {
                selectedOptionID = nil
            }
        } catch {
            guard generation == probeGeneration else { return }
            probeResult = nil
            probeError = error.localizedDescription
        }
        isProbing = false
    }

    private func download() async {
        guard let option = selectedOption, !isDownloading else { return }
        isDownloading = true
        downloadError = nil
        defer { isDownloading = false }
        do {
            _ = try await store.downloadAndBindBookmarkVideo(
                assetID: asset.id,
                option: option,
                storagePolicy: storagePolicy
            )
            MobileHaptics.success()
            store.showToast(MobileAppStore.boundVideoToast(for: storagePolicy), tone: .success)
            dismiss()
        } catch {
            MobileHaptics.error()
            downloadError = error.localizedDescription
        }
    }
}
