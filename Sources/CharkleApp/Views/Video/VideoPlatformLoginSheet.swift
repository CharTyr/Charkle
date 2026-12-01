import AppKit
import CharkleCore
import SwiftUI
import WebKit

/// Native macOS `WKWebView` + `WKHTTPCookieStore` login sheet for Bilibili, YouTube, and Douyin.
/// Users authenticate directly on the official platform page; on confirmation, only cookies matching
/// the platform's allowlisted domains are encrypted into the macOS Keychain via `SyncAndAIStore`.
/// Dismantles `WKWebView` cleanly on dismiss for strictly 0% idle CPU.
public struct VideoPlatformLoginSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    public let platform: VideoAuthPlatform
    public let syncAndAI: SyncAndAIStore
    public let onSaved: ((VideoPlatformAccountStatus) -> Void)?

    @State private var currentURLString: String
    @State private var isLoadingPage: Bool = true
    @State private var isSavingCookies: Bool = false
    @State private var localError: String? = nil
    @State private var reloadNonce: UUID = UUID()
    @State private var webViewHolder = LoginWebViewHolder()

    public init(
        platform: VideoAuthPlatform,
        syncAndAI: SyncAndAIStore,
        onSaved: ((VideoPlatformAccountStatus) -> Void)? = nil
    ) {
        self.platform = platform
        self.syncAndAI = syncAndAI
        self.onSaved = onSaved
        self._currentURLString = State(initialValue: platform.loginURL.absoluteString)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "person.badge.key")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)

                VStack(alignment: .leading, spacing: 2) {
                    Text("登录 \(platform.displayName)")
                        .font(CharkleTheme.text(.headline, weight: .semibold))
                    Text("请在下方官方页面完成登录后，点击「完成并保存凭据」（凭据仅加密存放在本机钥匙串）")
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 12)

                Button {
                    reloadNonce = UUID()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                }
                .accessibilityLabel("重新加载登录页")
                .buttonStyle(SettingsSecondaryButtonStyle())
                .charkleTooltip("重新加载登录页", group: "video-login", edge: .bottom)

                Button("取消") {
                    teardownWebView()
                    dismiss()
                }
                .buttonStyle(SettingsSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(isSavingCookies)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ZStack(alignment: .top) {
                VideoPlatformLoginWebView(
                    initialURL: platform.loginURL,
                    reloadNonce: reloadNonce,
                    holder: webViewHolder,
                    onURLChanged: { urlStr in
                        currentURLString = urlStr
                    },
                    onLoadingChanged: { loading in
                        isLoadingPage = loading
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isLoadingPage {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                }
            }

            Divider()

            HStack(spacing: 10) {
                if let localError {
                    Label(localError, systemImage: "exclamationmark.triangle")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                } else {
                    Text(currentURLString)
                        .font(CharkleTheme.text(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 12)

                Button {
                    Task { await captureAndSaveCookies() }
                } label: {
                    HStack(spacing: 6) {
                        if isSavingCookies {
                            ProgressView().controlSize(.mini)
                        }
                        Text(isSavingCookies ? "正在校验…" : "完成并保存凭据")
                    }
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
                .disabled(isSavingCookies)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(CharkleTheme.surfaceElevated(for: colorScheme))
        }
        .frame(minWidth: 780, idealWidth: 860, minHeight: 580, idealHeight: 640)
        .onDisappear {
            teardownWebView()
        }
    }

    private func teardownWebView() {
        webViewHolder.teardown()
    }

    private func captureAndSaveCookies() async {
        guard !isSavingCookies else { return }
        isSavingCookies = true
        localError = nil
        defer { isSavingCookies = false }

        let allCookies = await webViewHolder.collectCookies()
        let mapped: [VideoCookieEntry] = allCookies.map { cookie in
            VideoCookieEntry(
                domain: cookie.domain,
                includeSubdomains: cookie.domain.hasPrefix("."),
                path: cookie.path,
                secure: cookie.isSecure,
                expires: Int64(cookie.expiresDate?.timeIntervalSince1970 ?? 0),
                name: cookie.name,
                value: cookie.value
            )
        }
        let filtered = VideoAuthCookieCodec.filterCookies(mapped, for: platform)
        guard !filtered.isEmpty else {
            localError = "未检测到 \(platform.displayName) 登录 Cookie，请先完成页面登录再重试。"
            return
        }
        if let saved = await syncAndAI.saveVideoPlatformSession(platform: platform, cookies: filtered) {
            onSaved?(saved)
            teardownWebView()
            dismiss()
        } else {
            localError = syncAndAI.errorMessage ?? "保存登录凭据失败，请稍后重试。"
        }
    }
}

@MainActor
private final class LoginWebViewHolder {
    weak var webView: WKWebView?

    func collectCookies() async -> [HTTPCookie] {
        guard let store = webView?.configuration.websiteDataStore.httpCookieStore else {
            return []
        }
        return await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    func teardown() {
        guard let webView else { return }
        webView.pauseAllMediaPlayback(completionHandler: nil)
        webView.closeAllMediaPresentations(completionHandler: nil)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.loadHTMLString("", baseURL: nil)
        self.webView = nil
    }
}

private struct VideoPlatformLoginWebView: NSViewRepresentable {
    let initialURL: URL
    let reloadNonce: UUID
    let holder: LoginWebViewHolder
    let onURLChanged: @MainActor (String) -> Void
    let onLoadingChanged: @MainActor (Bool) -> Void

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var lastReloadNonce: UUID?
        let onURLChanged: @MainActor (String) -> Void
        let onLoadingChanged: @MainActor (Bool) -> Void

        init(
            onURLChanged: @escaping @MainActor (String) -> Void,
            onLoadingChanged: @escaping @MainActor (Bool) -> Void
        ) {
            self.onURLChanged = onURLChanged
            self.onLoadingChanged = onLoadingChanged
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            onLoadingChanged(true)
            if let url = webView.url?.absoluteString {
                onURLChanged(url)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoadingChanged(false)
            if let url = webView.url?.absoluteString {
                onURLChanged(url)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onLoadingChanged(false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onLoadingChanged(false)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onURLChanged: onURLChanged, onLoadingChanged: onLoadingChanged)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        holder.webView = webView
        context.coordinator.lastReloadNonce = reloadNonce
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        holder.webView = nsView
        if context.coordinator.lastReloadNonce != reloadNonce {
            context.coordinator.lastReloadNonce = reloadNonce
            nsView.load(URLRequest(url: initialURL))
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.pauseAllMediaPlayback(completionHandler: nil)
        nsView.closeAllMediaPresentations(completionHandler: nil)
        nsView.stopLoading()
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
        nsView.loadHTMLString("", baseURL: nil)
    }
}
