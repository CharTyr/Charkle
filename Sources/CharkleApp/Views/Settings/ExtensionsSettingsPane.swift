import AppKit
import CharkleCanvas
import SwiftUI

/// Tab 8: 插件与扩展 (Extensions) — native integration hub for Charkle's Safari & Chrome
/// browser extensions (including one-click X Bookmarks & Xiaohongshu Collection batch import)
/// plus the bundled Figma / FigJam Bridge plugin.
public struct ExtensionsSettingsPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleExtensionBridge) private var environmentExtensionBridge

    public let coordinator: AppCoordinatorStore
    public let syncAndAI: SyncAndAIStore

    @State private var revealToken: Bool = false

    public init(coordinator: AppCoordinatorStore, syncAndAI: SyncAndAIStore) {
        self.coordinator = coordinator
        self.syncAndAI = syncAndAI
    }

    private var bridge: ExtensionBridgeController? {
        environmentExtensionBridge ?? CharkleRuntime.shared.activeSession?.extensionBridge
    }

    private var maskedToken: String {
        let raw = bridge?.accessToken ?? ""
        guard raw.count > 10 else { return String(repeating: "•", count: max(8, raw.count)) }
        return "\(raw.prefix(6))••••••••••••\(raw.suffix(4))"
    }

    public var body: some View {
        let pluginDir = FigmaBridgeExporter.bundledPluginDirectoryURL()
        let manifestURL = pluginDir?.appending(path: "manifest.json")
        let manifestPath = manifestURL?.path

        let extDir = ExtensionBridgeController.bundledBrowserExtensionDirectoryURL()
        let extManifestURL = extDir?.appending(path: "manifest.json")
        let safariEmbedded = ExtensionBridgeController.isSafariExtensionEmbedded()

        VStack(alignment: .leading, spacing: 18) {
            if let bridge {
                SettingsSection("浏览器扩展") {
                    SettingsRow(
                        title: "本地连接桥接",
                        subtitle: bridge.isRunning ? bridge.baseURL : bridge.lastError,
                        subtitleColor: bridge.isRunning
                            ? SettingsPalette.positiveInk(for: colorScheme)
                            : .secondary
                    ) {
                        HStack(spacing: 10) {
                            SettingsStatusBadge(
                                bridge.isRunning ? "运行中" : "已暂停",
                                tint: bridge.isRunning ? SettingsPalette.positiveInk(for: colorScheme) : .secondary
                            )
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { bridge.isEnabled },
                                    set: { newVal in
                                        guard bridge.isEnabled != newVal else { return }
                                        bridge.isEnabled = newVal
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }
                    }

                    SettingsCardDivider()

                    SettingsRow(
                        title: "自动免密配对"
                    ) {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { bridge.allowLocalAutoPair },
                                set: { newVal in
                                    guard bridge.allowLocalAutoPair != newVal else { return }
                                    bridge.allowLocalAutoPair = newVal
                                }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!bridge.isEnabled)
                    }

                    SettingsCardDivider()

                    SettingsRow(
                        title: "Safari 扩展",
                        subtitle: safariEmbedded ? "已内置" : "未找到内置扩展，请重新安装完整版应用"
                    ) {
                        Button("扩展设置") {
                            bridge.openSafariExtensionPreferences()
                        }
                        .buttonStyle(SettingsPrimaryButtonStyle())
                        .fixedSize()
                    }

                    SettingsCardDivider()

                    SettingsRow(
                        title: "Chrome / Arc / Edge / Brave",
                        subtitle: extManifestURL != nil ? "已内置" : "未找到内置扩展，请重新安装完整版应用"
                    ) {
                        if let extDir {
                            Button("打开目录") {
                                NSWorkspace.shared.activateFileViewerSelecting([extManifestURL ?? extDir])
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()
                        }
                    }

                    SettingsCardDivider()

                    InlineGuideDisclosure("地址与访问令牌") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .center, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("服务地址")
                                        .font(CharkleTheme.text(.caption, weight: .semibold))
                                    Text(bridge.baseURL)
                                        .font(CharkleTheme.text(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                Spacer()
                                Button("复制") {
                                    SettingsHelpers.copyToClipboard(
                                        bridge.baseURL,
                                        toast: "已复制地址",
                                        syncAndAI: syncAndAI
                                    )
                                }
                                .buttonStyle(SettingsSecondaryButtonStyle())
                                .fixedSize()
                            }

                            CharkleHairlineDivider()

                            HStack(alignment: .center, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("访问令牌")
                                        .font(CharkleTheme.text(.caption, weight: .semibold))
                                    Text(revealToken ? bridge.accessToken : maskedToken)
                                        .font(CharkleTheme.text(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                Spacer()
                                HStack(spacing: 6) {
                                    Button(revealToken ? "隐藏" : "显示") {
                                        revealToken.toggle()
                                    }
                                    .buttonStyle(SettingsSecondaryButtonStyle())
                                    .fixedSize()

                                    Button("复制") {
                                        SettingsHelpers.copyToClipboard(
                                            bridge.accessToken,
                                            toast: "已复制令牌",
                                            syncAndAI: syncAndAI
                                        )
                                    }
                                    .buttonStyle(SettingsSecondaryButtonStyle())
                                    .fixedSize()

                                    Button("重置") {
                                        _ = bridge.regenerateToken()
                                        coordinator.showToast("已重置访问令牌", icon: "key.fill", tone: .success)
                                    }
                                    .buttonStyle(SettingsSecondaryButtonStyle())
                                    .fixedSize()
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            SettingsSection("Figma / FigJam") {
                SettingsRow(
                    title: "Figma Bridge 插件",
                    subtitle: manifestURL != nil ? "已内置" : "未找到内置插件，请重新安装完整版应用",
                    subtitleColor: manifestURL != nil
                        ? SettingsPalette.positiveInk(for: colorScheme)
                        : SettingsPalette.warningInk(for: colorScheme)
                ) {
                    if let manifestURL {
                        Button("安装插件") {
                            NSWorkspace.shared.activateFileViewerSelecting([manifestURL])
                        }
                        .buttonStyle(SettingsPrimaryButtonStyle())
                        .fixedSize()
                    }
                }

                if let manifestPath {
                    SettingsCardDivider()

                    SettingsRow(
                        title: "manifest.json",
                        subtitle: manifestPath
                    ) {
                        Button("复制路径") {
                            SettingsHelpers.copyToClipboard(
                                manifestPath,
                                toast: "已复制路径",
                                syncAndAI: syncAndAI
                            )
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                    }
                }
            }
        }
    }
}
