import CharkleCore
import SwiftUI

/// AI 与自动打标: TypeSafe connection (API key kept only in this device's Keychain), the closed-set tagging
/// rules and the semantic search toggle. Changes apply on「保存」; an empty key field keeps the saved key.
struct MobileAITaggingSettingsView: View {
    @Bindable var store: MobileAppStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource

    @State private var draft = TypeSafeExperimentalConfig()
    @State private var apiKeyDraft = ""
    @State private var hasLoadedDraft = false
    @State private var isSaving = false
    @State private var connectionStatus: ConnectionStatus = .idle
    @State private var isConfirmingClearKey = false
    @State private var isCustomEndpointExpanded = false

    private enum ConnectionStatus: Equatable {
        case idle
        case succeeded(Int)
        case failed(String)
    }

    private var accent: Color {
        MobileTheme.accent(for: colorScheme, source: accentSource)
    }

    private var trimmedKey: String {
        apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Remote endpoints must use HTTPS (the client only allows plain HTTP for localhost).
    private var endpointIsValid: Bool {
        let raw = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return true }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else {
            return false
        }
        if scheme == "https" { return true }
        return scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host)
    }

    private var hasUnsavedChanges: Bool {
        draft != store.typeSafeConfig || !trimmedKey.isEmpty
    }

    var body: some View {
        Form {
            Section {
                Toggle("启用 TypeSafe 闭集打标", isOn: $draft.enabled)
                    .tint(accent)

                SecureField(
                    store.hasStoredTypeSafeKey ? "已保存在本机钥匙串（留空不变）" : "粘贴 TypeSafe API 密钥",
                    text: $apiKeyDraft
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                HStack {
                    TextField("模型", text: $draft.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !store.typeSafeModels.isEmpty {
                        Menu {
                            ForEach(store.typeSafeModels) { model in
                                Button(model.name) { draft.model = model.name }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .accessibilityLabel("选择模型")
                    }
                }

                Button {
                    Task { await testConnection() }
                } label: {
                    HStack(spacing: 8) {
                        if store.isTestingTypeSafe {
                            ProgressView().controlSize(.small)
                            Text("测试中…")
                        } else {
                            Text("测试连接")
                        }
                    }
                }
                .disabled(store.isTestingTypeSafe || !endpointIsValid || (trimmedKey.isEmpty && !store.hasStoredTypeSafeKey))

                switch connectionStatus {
                case .idle:
                    EmptyView()
                case .succeeded(let count):
                    Label("连接成功，发现 \(count) 个模型", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(MobileTheme.positive(for: colorScheme))
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 13))
                        .foregroundStyle(MobileTheme.destructive(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }

                DisclosureGroup("自定义服务地址", isExpanded: $isCustomEndpointExpanded) {
                    TextField("https://api.typesafe.ai", text: $draft.baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !endpointIsValid {
                        Text("自定义地址需要使用 HTTPS")
                            .font(.system(size: 12))
                            .foregroundStyle(MobileTheme.destructive(for: colorScheme))
                    }
                }

                if store.hasStoredTypeSafeKey {
                    Button("清除已保存密钥", role: .destructive) {
                        isConfirmingClearKey = true
                    }
                }
            } header: {
                Text("服务与连接")
            } footer: {
                Text("密钥只加密保存在本机钥匙串，不随云盘同步，每台设备需要单独填写。")
            }

            if draft.enabled {
                Section {
                    Toggle("启用闭集自动打标", isOn: $draft.enableClosedSetTagging)
                        .tint(accent)
                    if draft.enableClosedSetTagging {
                        Toggle("高置信度自动应用为正式标签", isOn: $draft.autoApplyHighConfidenceTags)
                            .tint(accent)
                        thresholdRow(
                            title: "高置信度阈值",
                            value: Binding(
                                get: { draft.highConfidenceTagThreshold },
                                set: { next in
                                    draft.highConfidenceTagThreshold = next
                                    // Suggestions can never require more confidence than auto-applied tags.
                                    if draft.suggestedTagThreshold > next {
                                        draft.suggestedTagThreshold = next
                                    }
                                }
                            ),
                            range: 0.70...0.95
                        )
                        thresholdRow(
                            title: "推荐标签阈值",
                            value: $draft.suggestedTagThreshold,
                            range: 0.30...max(0.31, min(0.85, draft.highConfidenceTagThreshold))
                        )
                    }
                } header: {
                    Text("闭集打标规则")
                } footer: {
                    Text("只从素材库已有的标签中挑选，不会编造新标签。达到高置信度的标签直接加入，其余出现在检查器的「推荐标签」里，可单个或全部采纳。")
                }

                Section {
                    Toggle("语义搜索精排", isOn: $draft.enableSemanticSearch)
                        .tint(accent)
                } footer: {
                    Text("搜索时用 TypeSafe 对结果重新排序。")
                }
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Spacer()
                        if isSaving {
                            ProgressView().controlSize(.small)
                        }
                        Text("保存")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(isSaving || !hasUnsavedChanges || !endpointIsValid)
            }
        }
        .navigationTitle("AI 与自动打标")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.loadTypeSafeState()
            if !hasLoadedDraft {
                draft = store.typeSafeConfig
                hasLoadedDraft = true
            }
        }
        .confirmationDialog("清除本机保存的 TypeSafe 密钥？", isPresented: $isConfirmingClearKey, titleVisibility: .visible) {
            Button("清除密钥", role: .destructive) {
                Task {
                    if await store.clearTypeSafeKey() {
                        connectionStatus = .idle
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清除后闭集打标会停用，直到重新填写密钥。")
        }
    }

    private func thresholdRow(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.02)
                .tint(accent)
        }
    }

    private func testConnection() async {
        connectionStatus = .idle
        switch await store.testTypeSafeConnection(config: draft, apiKey: trimmedKey.isEmpty ? nil : trimmedKey) {
        case .success(let models):
            connectionStatus = .succeeded(models.count)
            if !models.isEmpty && !models.contains(where: { $0.name == draft.model }) {
                draft.model = models[0].name
            }
        case .failure(let error):
            connectionStatus = .failed(error.localizedDescription)
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        // An empty field keeps the saved key; clearing is a separate, confirmed action.
        let key: String? = trimmedKey.isEmpty ? nil : trimmedKey
        if await store.saveTypeSafeConfig(draft, apiKey: key) {
            apiKeyDraft = ""
            draft = store.typeSafeConfig
        }
    }
}
