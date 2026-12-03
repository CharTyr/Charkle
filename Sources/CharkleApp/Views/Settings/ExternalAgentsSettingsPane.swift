import CharkleCore
import SwiftUI

/// Tab 7: 外部 Agent (Pure MCP v2) — Dual-transport MCP setup:
/// 1. Local headless `stdio` MCP (`charkle mcp`, works even when `Charkle.app` is closed)
/// 2. Streamable HTTP MCP (`/api/v1/mcp` + Scoped Bearer Tokens) for remote / cross-machine Agents
public struct ExternalAgentsSettingsPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleExtensionBridge) private var environmentExtensionBridge

    public let syncAndAI: SyncAndAIStore

    @State private var draftConfig: ExternalAgentConfig = ExternalAgentConfig()
    @State private var newTokenName: String = ""
    @State private var newTokenScope: ExternalAgentAccessLevel = .inboxAndEnrich

    private static let samplePrompts: [(title: String, prompt: String)] = [
        ("找图建板", "用 Charkle 挑 10 张温暖胶片质感、奶油色调的咖啡馆参考图，去重后生成一块名为「早秋咖啡馆」的情绪板。"),
        ("整理收件箱", "查看 Charkle 收件箱未整理素材并给出文件夹归类预览，我确认后再批量归档。"),
        ("去重清理", "扫描 Charkle 重复图片并对比画质，确认后合并标签并将低画质副本移至废纸篓。"),
        ("撤回整理", "查看 Charkle 最近一次外部 Agent 整理记录并回滚。")
    ]

    public init(syncAndAI: SyncAndAIStore) {
        self.syncAndAI = syncAndAI
    }

    private var bridge: ExtensionBridgeController? {
        environmentExtensionBridge ?? CharkleRuntime.shared.activeSession?.extensionBridge
    }

    public var body: some View {
        let helperPath = syncAndAI.resolvedHelperMCPPath()
        let helperReady = syncAndAI.isBundledHelperAvailable
        let claudeCodeCmd = "claude mcp add charkle -- \"\(helperPath)\" mcp"
        let codexCmd = "codex mcp add charkle -- \"\(helperPath)\" mcp"
        let stdioJSON = """
        {
          "mcpServers": {
            "charkle": {
              "command": "\(helperPath)",
              "args": ["mcp"]
            }
          }
        }
        """

        let localEndpoint = bridge?.mcpLocalEndpointURL ?? "http://127.0.0.1:41937/api/v1/mcp"
        let activeEndpoint = (draftConfig.allowRemoteHTTPMCP ? bridge?.mcpRemoteEndpointURL : nil) ?? localEndpoint
        let isBridgeRunning = bridge?.isRunning ?? false
        let previewToken = syncAndAI.lastCreatedAgentTokenPlaintext ?? "<你的_CHARKLE_MCP_TOKEN>"
        let httpJSON = """
        {
          "mcpServers": {
            "charkle-remote": {
              "type": "http",
              "url": "\(activeEndpoint)",
              "headers": {
                "Authorization": "Bearer \(previewToken)"
              }
            }
          }
        }
        """

        let stdioEnabledBinding = Binding<Bool>(
            get: { draftConfig.mcpEnabled },
            set: { newValue in
                draftConfig.mcpEnabled = newValue
                syncAndAI.saveExternalAgentConfig(draftConfig)
            }
        )
        let httpEnabledBinding = Binding<Bool>(
            get: { draftConfig.httpMCPEnabled },
            set: { newValue in
                draftConfig.httpMCPEnabled = newValue
                syncAndAI.saveExternalAgentConfig(draftConfig)
            }
        )
        let remoteBindBinding = Binding<Bool>(
            get: { draftConfig.allowRemoteHTTPMCP },
            set: { newValue in
                draftConfig.allowRemoteHTTPMCP = newValue
                syncAndAI.saveExternalAgentConfig(draftConfig)
            }
        )
        let accessBinding = Binding<ExternalAgentAccessLevel>(
            get: { draftConfig.accessLevel },
            set: { newLevel in
                draftConfig.accessLevel = newLevel
                syncAndAI.saveExternalAgentConfig(draftConfig)
            }
        )

        VStack(alignment: .leading, spacing: 18) {
            SettingsSection("MCP 服务") {
                SettingsRow(
                    title: "本机 MCP（stdio）",
                    subtitle: stdioStatusSubtitle(enabled: draftConfig.mcpEnabled, helperReady: helperReady),
                    subtitleColor: !draftConfig.mcpEnabled
                        ? .secondary
                        : (helperReady
                            ? SettingsPalette.positiveInk(for: colorScheme)
                            : SettingsPalette.warningInk(for: colorScheme))
                ) {
                    HStack(spacing: 10) {
                        SettingsStatusBadge(
                            draftConfig.mcpEnabled ? "已开启" : "已关闭",
                            tint: draftConfig.mcpEnabled
                                ? SettingsPalette.positiveInk(for: colorScheme)
                                : SettingsPalette.sectionLabel(for: colorScheme)
                        )
                        Toggle("", isOn: stdioEnabledBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                if draftConfig.mcpEnabled {
                    SettingsCardDivider()

                    SettingsRow(
                        title: "访问权限"
                    ) {
                        Picker("", selection: accessBinding) {
                            ForEach(ExternalAgentAccessLevel.allCases, id: \.self) { level in
                                Text(level.displayTitle).tag(level)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 286)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "HTTP MCP",
                    subtitle: httpStatusSubtitle(enabled: draftConfig.httpMCPEnabled, isRunning: isBridgeRunning, endpoint: activeEndpoint),
                    subtitleColor: draftConfig.httpMCPEnabled && isBridgeRunning
                        ? SettingsPalette.positiveInk(for: colorScheme)
                        : .secondary
                ) {
                    HStack(spacing: 10) {
                        SettingsStatusBadge(
                            draftConfig.httpMCPEnabled ? (isBridgeRunning ? "监听中" : "已开启") : "已关闭",
                            tint: draftConfig.httpMCPEnabled && isBridgeRunning
                                ? SettingsPalette.positiveInk(for: colorScheme)
                                : SettingsPalette.sectionLabel(for: colorScheme)
                        )
                        Toggle("", isOn: httpEnabledBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                if draftConfig.httpMCPEnabled {
                    SettingsCardDivider()

                    SettingsRow(
                        title: "允许局域网远程接入"
                    ) {
                        Toggle("", isOn: remoteBindBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                if draftConfig.mcpEnabled || draftConfig.httpMCPEnabled {
                    SettingsCardDivider()

                    SettingsRow(
                        title: "连通性检查",
                        subtitle: syncAndAI.externalAgentSelfCheckSummary,
                        subtitleColor: selfCheckSubtitleColor()
                    ) {
                        Button(syncAndAI.isRunningExternalAgentSelfCheck ? "检查中…" : "运行检查") {
                            Task { await syncAndAI.runExternalAgentSelfCheck() }
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .disabled(syncAndAI.isRunningExternalAgentSelfCheck)
                        .fixedSize()
                    }
                }
            }

            if draftConfig.httpMCPEnabled {
                SettingsSection("远程连接与密钥") {
                    SettingsRow(
                        title: "接口地址",
                        subtitle: activeEndpoint
                    ) {
                        HStack(spacing: 8) {
                            Button("复制地址") {
                                SettingsHelpers.copyToClipboard(
                                    activeEndpoint,
                                    toast: "已复制地址",
                                    syncAndAI: syncAndAI
                                )
                            }
                            .buttonStyle(SettingsSecondaryButtonStyle())
                            .fixedSize()

                            Button("复制配置") {
                                SettingsHelpers.copyToClipboard(
                                    httpJSON,
                                    toast: "已复制配置",
                                    syncAndAI: syncAndAI
                                )
                            }
                            .buttonStyle(SettingsPrimaryButtonStyle())
                            .fixedSize()
                        }
                    }

                    SettingsCardDivider()

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField("密钥名称", text: $newTokenName)
                                .textFieldStyle(.roundedBorder)
                                .font(CharkleTheme.text(.caption))

                            Picker("", selection: $newTokenScope) {
                                ForEach(ExternalAgentAccessLevel.allCases, id: \.self) { level in
                                    Text(level.displayTitle).tag(level)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 136)

                            Button("新建密钥") {
                                syncAndAI.createExternalAgentToken(name: newTokenName, accessLevel: newTokenScope)
                                newTokenName = ""
                                draftConfig = syncAndAI.externalAgentConfig
                            }
                            .buttonStyle(SettingsPrimaryButtonStyle())
                            .fixedSize()
                        }

                        if let freshToken = syncAndAI.lastCreatedAgentTokenPlaintext {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("仅显示一次，请立即复制")
                                        .font(CharkleTheme.text(.caption, weight: .semibold))
                                        .foregroundStyle(SettingsPalette.positiveInk(for: colorScheme))
                                    Spacer()
                                    Button("复制") {
                                        SettingsHelpers.copyToClipboard(
                                            freshToken,
                                            toast: "已复制密钥",
                                            syncAndAI: syncAndAI
                                        )
                                    }
                                    .buttonStyle(SettingsSecondaryButtonStyle())
                                    .fixedSize()
                                    Button("隐藏") {
                                        syncAndAI.clearCreatedAgentTokenBanner()
                                    }
                                    .buttonStyle(SettingsSecondaryButtonStyle())
                                    .fixedSize()
                                }
                                SettingsCodeSnippet(freshToken)
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous)
                                    .fill(SettingsPalette.positiveInk(for: colorScheme).opacity(0.08))
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    if !draftConfig.tokens.isEmpty {
                        SettingsCardDivider()

                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(draftConfig.tokens.enumerated()), id: \.element.id) { index, token in
                                if index > 0 {
                                    CharkleHairlineDivider()
                                }
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(token.name)
                                                .font(CharkleTheme.text(.caption, weight: .semibold))
                                            SettingsStatusBadge(
                                                token.accessLevel.displayTitle,
                                                tint: token.isEnabled
                                                    ? SettingsPalette.positiveInk(for: colorScheme)
                                                    : SettingsPalette.sectionLabel(for: colorScheme)
                                            )
                                        }
                                        Text("\(token.tokenPrefix)…")
                                            .font(CharkleTheme.text(.caption, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer(minLength: 8)

                                    Toggle("", isOn: Binding(
                                        get: { token.isEnabled },
                                        set: { enabled in
                                            syncAndAI.setExternalAgentTokenEnabled(id: token.id, enabled: enabled)
                                            draftConfig = syncAndAI.externalAgentConfig
                                        }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)

                                    Button("吊销") {
                                        syncAndAI.revokeExternalAgentToken(id: token.id)
                                        draftConfig = syncAndAI.externalAgentConfig
                                    }
                                    .buttonStyle(SettingsSecondaryButtonStyle())
                                    .fixedSize()
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }

                    InlineGuideDisclosure("查看 JSON 配置") {
                        SettingsCodeSnippet(httpJSON)
                    }
                }
            }

            SettingsSection(
                "本机客户端",
                caption: draftConfig.mcpEnabled ? nil : "需先开启本机 MCP"
            ) {
                SettingsRow(
                    title: "Claude Code / Codex"
                ) {
                    Button("复制命令") {
                        SettingsHelpers.copyToClipboard(
                            claudeCodeCmd,
                            toast: "已复制接入命令",
                            syncAndAI: syncAndAI
                        )
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .fixedSize()
                }

                InlineGuideDisclosure("查看终端命令") {
                    SettingsCodeSnippet(claudeCodeCmd + "\n" + codexCmd)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "Antigravity / Cursor / Claude Desktop"
                ) {
                    Button("复制配置") {
                        SettingsHelpers.copyToClipboard(
                            stdioJSON,
                            toast: "已复制配置",
                            syncAndAI: syncAndAI
                        )
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                }

                InlineGuideDisclosure("查看 JSON 配置") {
                    SettingsCodeSnippet(stdioJSON)
                }
            }
            .opacity(draftConfig.mcpEnabled ? 1.0 : 0.72)

            SettingsSection("常用指令") {
                HStack(spacing: 8) {
                    ForEach(Self.samplePrompts, id: \.title) { item in
                        Button {
                            SettingsHelpers.copyToClipboard(
                                item.prompt,
                                toast: "已复制「\(item.title)」指令",
                                syncAndAI: syncAndAI
                            )
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10.5))
                                Text(item.title)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(SettingsSecondaryButtonStyle())
                        .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .onAppear {
            draftConfig = syncAndAI.externalAgentConfig
        }
        .onChange(of: syncAndAI.externalAgentConfig) { _, latest in
            draftConfig = latest
        }
    }

    private func stdioStatusSubtitle(enabled: Bool, helperReady: Bool) -> String? {
        guard enabled else { return nil }
        return helperReady ? "已就绪" : "未找到内置助手，请使用完整版应用"
    }

    private func httpStatusSubtitle(enabled: Bool, isRunning: Bool, endpoint: String) -> String? {
        guard enabled else { return nil }
        return isRunning ? endpoint : "等待服务启动"
    }

    private func selfCheckSubtitleColor() -> Color {
        guard let passed = syncAndAI.externalAgentSelfCheckPassed else { return .secondary }
        return passed
            ? SettingsPalette.positiveInk(for: colorScheme)
            : SettingsPalette.warningInk(for: colorScheme)
    }
}
