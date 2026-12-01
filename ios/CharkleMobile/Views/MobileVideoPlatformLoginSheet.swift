import CharkleCore
import SwiftUI
import UIKit
import WebKit

/// Official sign-in page for Bilibili, YouTube and Douyin inside a non-persistent `WKWebView`.
/// The user signs in on the platform's own page (passwords, SMS, QR codes, 2FA and OAuth popups all stay
/// with the platform); on「完成并保存」only cookies for the platform's allowlisted domains are stored in this
/// device's Keychain. Nothing is written to WebKit's persistent store or to files, and the web view is torn
/// down on close so it costs no CPU afterwards.
struct MobileVideoPlatformLoginSheet: View {
    @Bindable var store: MobileAppStore
    let platform: VideoAuthPlatform
    var onSaved: ((VideoPlatformAccountStatus) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var holder = MobileLoginWebViewHolder()
    @State private var isLoadingPage = true
    @State private var isSaving = false
    @State private var localError: String?
    @State private var reloadNonce = UUID()
    @State private var usesDesktopPage = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let popupHost = holder.activePopupHost {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(MobileTheme.accent(for: colorScheme))
                        Text("正在第三方验证窗口（\(popupHost)）")
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 6)
                        Button("返回登录页") {
                            holder.closeTopPopup()
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(MobileTheme.accentSoft(for: colorScheme))
                }

                ZStack(alignment: .top) {
                    MobileVideoPlatformLoginWebView(
                        initialURL: platform.loginURL,
                        userAgent: userAgent,
                        reloadNonce: reloadNonce,
                        holder: holder,
                        onLoadingChanged: { isLoadingPage = $0 }
                    )
                    if isLoadingPage {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    if let localError {
                        Label(localError, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(MobileTheme.warning(for: colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("在上方官方页面完成登录后点「完成并保存」。凭据只加密保存在本机钥匙串，不随云盘同步。")
                            .font(.system(size: 12))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        Task { await captureAndSave() }
                    } label: {
                        HStack(spacing: 6) {
                            if isSaving {
                                ProgressView().controlSize(.small).tint(.white)
                            }
                            Text(isSaving ? "正在校验…" : "完成并保存")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MobileButtonStyle(.accent, size: .md, fullWidth: true))
                    .disabled(isSaving)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(MobileTheme.surfaceElevated(for: colorScheme))
            }
            .navigationTitle("登录 \(platform.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        holder.teardown()
                        dismiss()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("重新加载", systemImage: "arrow.clockwise") {
                            reloadNonce = UUID()
                        }
                        if platform != .youtube {
                            Button(
                                usesDesktopPage ? "切换手机版页面" : "切换电脑版页面",
                                systemImage: usesDesktopPage ? "iphone" : "desktopcomputer"
                            ) {
                                usesDesktopPage.toggle()
                                reloadNonce = UUID()
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多")
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .onDisappear {
            holder.teardown()
        }
    }

    /// Mobile Safari for touch-friendly Bilibili / Douyin pages on iPhone; desktop Safari on iPad or on
    /// request (QR-code login). Google rejects sign-in from user agents without the Safari token.
    private var userAgent: String {
        let desktop = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        let mobile = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        if platform == .youtube {
            return horizontalSizeClass == .regular ? desktop : mobile
        }
        return usesDesktopPage || horizontalSizeClass == .regular ? desktop : mobile
    }

    private func captureAndSave() async {
        guard !isSaving else { return }
        isSaving = true
        localError = nil
        defer { isSaving = false }

        let cookies = await holder.collectCookies()
        let mapped = cookies.map { cookie in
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
            localError = "还没有检测到 \(platform.displayName) 的登录状态，请先在页面上完成登录。"
            return
        }
        do {
            let saved = try await store.saveVideoPlatformSession(platform: platform, cookies: filtered)
            onSaved?(saved)
            holder.teardown()
            dismiss()
        } catch {
            localError = error.localizedDescription
        }
    }
}

/// Owns the main web view and the stack of OAuth / 2FA popups, and tears all of them down together.
@Observable
@MainActor
final class MobileLoginWebViewHolder {
    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored weak var container: UIView?
    @ObservationIgnored private var popups: [WKWebView] = []
    private(set) var activePopupHost: String?

    func collectCookies() async -> [HTTPCookie] {
        guard let cookieStore = webView?.configuration.websiteDataStore.httpCookieStore else { return [] }
        return await cookieStore.allCookies()
    }

    func pushPopup(_ popup: WKWebView) {
        guard let container else { return }
        popup.frame = container.bounds
        popup.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(popup)
        popups.append(popup)
        refreshPopupHost()
    }

    func removePopup(_ popup: WKWebView) {
        tearDownWebView(popup)
        popup.removeFromSuperview()
        popups.removeAll { $0 === popup }
        refreshPopupHost()
    }

    func closeTopPopup() {
        guard let top = popups.last else { return }
        removePopup(top)
    }

    func refreshPopupHost() {
        activePopupHost = popups.last.map { $0.url?.host ?? "验证页面" }
    }

    func teardown() {
        for popup in popups.reversed() {
            tearDownWebView(popup)
            popup.removeFromSuperview()
        }
        popups.removeAll()
        activePopupHost = nil
        if let webView {
            tearDownWebView(webView)
        }
        webView = nil
    }

    private func tearDownWebView(_ webView: WKWebView) {
        webView.pauseAllMediaPlayback(completionHandler: nil)
        webView.closeAllMediaPresentations(completionHandler: nil)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.loadHTMLString("", baseURL: nil)
    }
}

private struct MobileVideoPlatformLoginWebView: UIViewRepresentable {
    let initialURL: URL
    let userAgent: String
    let reloadNonce: UUID
    let holder: MobileLoginWebViewHolder
    let onLoadingChanged: @MainActor (Bool) -> Void

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var lastReloadNonce: UUID?
        weak var holder: MobileLoginWebViewHolder?
        var onLoadingChanged: @MainActor (Bool) -> Void

        init(holder: MobileLoginWebViewHolder, onLoadingChanged: @escaping @MainActor (Bool) -> Void) {
            self.holder = holder
            self.onLoadingChanged = onLoadingChanged
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            if webView === holder?.webView { onLoadingChanged(true) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if webView === holder?.webView {
                onLoadingChanged(false)
            } else {
                holder?.refreshPopupHost()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if webView === holder?.webView { onLoadingChanged(false) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if webView === holder?.webView { onLoadingChanged(false) }
        }

        /// OAuth and 2FA windows: keep WebKit's configuration so `window.opener` / `postMessage` still work.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            let popup = WKWebView(frame: .zero, configuration: configuration)
            popup.customUserAgent = webView.customUserAgent
            popup.navigationDelegate = self
            popup.uiDelegate = self
            holder?.pushPopup(popup)
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            guard webView !== holder?.webView else { return }
            holder?.removePopup(webView)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(holder: holder, onLoadingChanged: onLoadingChanged)
    }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .systemBackground
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let webView = WKWebView(frame: container.bounds, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.customUserAgent = userAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        container.addSubview(webView)
        holder.webView = webView
        holder.container = container
        context.coordinator.lastReloadNonce = reloadNonce
        webView.load(URLRequest(url: initialURL))
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onLoadingChanged = onLoadingChanged
        guard let webView = holder.webView, context.coordinator.lastReloadNonce != reloadNonce else { return }
        context.coordinator.lastReloadNonce = reloadNonce
        webView.customUserAgent = userAgent
        webView.load(URLRequest(url: initialURL))
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.holder?.teardown()
        for subview in uiView.subviews {
            subview.removeFromSuperview()
        }
    }
}
