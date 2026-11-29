import Foundation

/// Video platforms supporting Vault-encrypted login sessions for high-resolution probing & downloads.
public nonisolated enum VideoAuthPlatform: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case bilibili
    case youtube
    case douyin

    public var id: String { rawValue }

    /// Canonical cross-platform vault key matching `.trellis/spec/cross-platform/index.md` §6.6.
    public var vaultKey: String {
        switch self {
        case .bilibili: "video.auth.session.bilibili.v1"
        case .youtube: "video.auth.session.youtube.v1"
        case .douyin: "video.auth.session.douyin.v1"
        }
    }

    public var displayName: String {
        switch self {
        case .bilibili: "Bilibili"
        case .youtube: "YouTube"
        case .douyin: "抖音"
        }
    }

    public var loginURL: URL {
        switch self {
        case .bilibili:
            URL(string: "https://passport.bilibili.com/login")!
        case .youtube:
            URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F")!
        case .douyin:
            URL(string: "https://www.douyin.com/")!
        }
    }

    public var cookieDomains: [String] {
        switch self {
        case .bilibili: ["bilibili.com", "bilivideo.com", "hdslb.com"]
        case .youtube: ["youtube.com", "google.com", "youtu.be"]
        case .douyin: ["douyin.com", "iesdouyin.com"]
        }
    }

    public static func from(socialPlatform: SocialPlatform) -> VideoAuthPlatform? {
        switch socialPlatform {
        case .bilibili: .bilibili
        case .youtube: .youtube
        case .douyin: .douyin
        default: nil
        }
    }

    public static func detect(from url: URL) -> VideoAuthPlatform? {
        if let ref = VideoPlatformURLParser.parse(url) {
            switch ref {
            case .bilibili: return .bilibili
            case .youtube: return .youtube
            }
        }
        if DouyinURLParser.parse(url) != nil || DouyinURLParser.isDouyinMediaHost(url.host()) {
            return .douyin
        }
        guard let host = url.host()?.lowercased() else { return nil }
        if host == "bilibili.com" || host.hasSuffix(".bilibili.com") { return .bilibili }
        if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" { return .youtube }
        if host == "douyin.com" || host.hasSuffix(".douyin.com") || host == "iesdouyin.com" || host.hasSuffix(".iesdouyin.com") {
            return .douyin
        }
        return nil
    }
}

public nonisolated struct VideoCookieEntry: Codable, Hashable, Sendable {
    public var domain: String
    public var includeSubdomains: Bool
    public var path: String
    public var secure: Bool
    /// Unix expiration timestamp in seconds (`0` for session cookies).
    public var expires: Int64
    public var name: String
    public var value: String

    public init(
        domain: String,
        includeSubdomains: Bool = true,
        path: String = "/",
        secure: Bool = true,
        expires: Int64 = 0,
        name: String,
        value: String
    ) {
        self.domain = domain
        self.includeSubdomains = includeSubdomains
        self.path = path
        self.secure = secure
        self.expires = expires
        self.name = name
        self.value = value
    }
}

public nonisolated struct VideoPlatformAccountStatus: Codable, Hashable, Identifiable, Sendable {
    public var id: String { platform.rawValue }
    public var platform: VideoAuthPlatform
    public var signedIn: Bool
    public var displayName: String?
    public var handle: String?
    public var avatarURL: String?
    public var isVIP: Bool
    public var vipLabel: String?
    public var cookieCount: Int
    public var updatedAt: Date?

    public init(
        platform: VideoAuthPlatform,
        signedIn: Bool = false,
        displayName: String? = nil,
        handle: String? = nil,
        avatarURL: String? = nil,
        isVIP: Bool = false,
        vipLabel: String? = nil,
        cookieCount: Int = 0,
        updatedAt: Date? = nil
    ) {
        self.platform = platform
        self.signedIn = signedIn
        self.displayName = displayName
        self.handle = handle
        self.avatarURL = avatarURL
        self.isVIP = isVIP
        self.vipLabel = vipLabel
        self.cookieCount = cookieCount
        self.updatedAt = updatedAt
    }

    public static func signedOut(_ platform: VideoAuthPlatform) -> VideoPlatformAccountStatus {
        VideoPlatformAccountStatus(platform: platform, signedIn: false)
    }
}

public nonisolated struct StoredVideoPlatformSession: Codable, Hashable, Sendable {
    public var status: VideoPlatformAccountStatus
    public var cookies: [VideoCookieEntry]

    public init(status: VideoPlatformAccountStatus, cookies: [VideoCookieEntry]) {
        self.status = status
        self.cookies = cookies
    }
}

/// RAII single-use Netscape cookie file for external tools (`yt-dlp --cookies <path>`).
/// Overwrites file bytes with zeroes and unlinks immediately upon `cleanup()` or `deinit`.
public nonisolated final class EphemeralCookieFile: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var cleanedUp = false

    public init(cookies: [VideoCookieEntry], in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appending(path: ".charkle-ck-\(UUID().uuidString).txt")
        let content = VideoAuthCookieCodec.formatNetscapeCookiesTXT(cookies)
        let data = Data(content.utf8)
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: NSNumber(value: 0o600)]
        guard FileManager.default.createFile(atPath: target.path, contents: data, attributes: attrs) else {
            throw LibraryDatabaseError("无法创建临时受保护的 Cookie 文件。")
        }
        self.url = target
    }

    public func cleanup() {
        lock.lock()
        if cleanedUp {
            lock.unlock()
            return
        }
        cleanedUp = true
        lock.unlock()

        if let handle = try? FileHandle(forUpdating: url) {
            if let size = try? handle.seekToEnd(), size > 0 {
                try? handle.seek(toOffset: 0)
                let zeros = Data(repeating: 0, count: Int(min(size, 1_048_576)))
                try? handle.write(contentsOf: zeros)
                try? handle.synchronize()
            }
            try? handle.close()
        }
        try? FileManager.default.removeItem(at: url)
    }

    deinit {
        cleanup()
    }
}

/// Pure cookie sanitization, authentication detection, HTTP header building, and Netscape encoding.
public nonisolated enum VideoAuthCookieCodec {
    /// Strips `\r`, `\n`, `\t`, and `\0` so cookie headers and Netscape files cannot be injected.
    public static func sanitizeToken(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v != 0x0D && v != 0x0A && v != 0x09 && v != 0x00
        })
    }

    public static func hasAuthenticatedCookies(
        for platform: VideoAuthPlatform,
        cookies: [VideoCookieEntry]
    ) -> Bool {
        func hasNonEmpty(_ name: String) -> Bool {
            cookies.contains { $0.name == name && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        switch platform {
        case .bilibili:
            return hasNonEmpty("SESSDATA")
        case .youtube:
            return hasNonEmpty("__Secure-3PSID")
                || hasNonEmpty("__Secure-1PSID")
                || hasNonEmpty("SAPISID")
                || hasNonEmpty("__Secure-3PAPISID")
                || hasNonEmpty("SID")
        case .douyin:
            return hasNonEmpty("sessionid")
                || hasNonEmpty("sessionid_ss")
                || hasNonEmpty("sid_guard")
                || hasNonEmpty("uid_tt")
                || hasNonEmpty("uid_tt_ss")
        }
    }

    public static func cookieDomainMatchesHost(_ cookieDomain: String, host: String) -> Bool {
        let cleanDomain = cookieDomain
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "." })
            .lowercased()
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanDomain.isEmpty, !cleanHost.isEmpty else { return false }
        if cleanHost == cleanDomain { return true }
        return cleanHost.hasSuffix("." + cleanDomain)
    }

    public static func filterCookies(
        _ cookies: [VideoCookieEntry],
        for platform: VideoAuthPlatform
    ) -> [VideoCookieEntry] {
        cookies.filter { entry in
            let cleanDomain = entry.domain
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .drop(while: { $0 == "." })
                .lowercased()
            guard !cleanDomain.isEmpty else { return false }
            return platform.cookieDomains.contains { allowed in
                cleanDomain == allowed || cleanDomain.hasSuffix("." + allowed)
            }
        }
    }

    public static func buildHTTPCookieHeader(
        cookies: [VideoCookieEntry],
        host: String,
        nowUnix: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> String? {
        var pairs: [String] = []
        var seen = Set<String>()
        for entry in cookies {
            if entry.expires > 0 && entry.expires < nowUnix { continue }
            guard cookieDomainMatchesHost(entry.domain, host: host) else { continue }
            let name = sanitizeToken(entry.name)
            let value = sanitizeToken(entry.value)
            guard !name.isEmpty, !value.isEmpty, !name.contains(";"), !value.contains(";") else { continue }
            if seen.insert(name).inserted {
                pairs.append("\(name)=\(value)")
            }
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }

    public static func formatNetscapeCookiesTXT(_ cookies: [VideoCookieEntry]) -> String {
        var lines: [String] = [
            "# Netscape HTTP Cookie File",
            "# Generated transiently by Charkle",
            ""
        ]
        for entry in cookies {
            let domain = sanitizeToken(entry.domain.trimmingCharacters(in: .whitespacesAndNewlines))
            let name = sanitizeToken(entry.name.trimmingCharacters(in: .whitespacesAndNewlines))
            let value = sanitizeToken(entry.value.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !domain.isEmpty, !name.isEmpty else { continue }
            let normalizedDomain = entry.includeSubdomains && !domain.hasPrefix(".") ? ".\(domain)" : domain
            let includeFlag = entry.includeSubdomains ? "TRUE" : "FALSE"
            let rawPath = sanitizeToken(entry.path.trimmingCharacters(in: .whitespacesAndNewlines))
            let path = rawPath.isEmpty ? "/" : rawPath
            let secureFlag = entry.secure ? "TRUE" : "FALSE"
            let expires = max(Int64(0), entry.expires)
            lines.append("\(normalizedDomain)\t\(includeFlag)\t\(path)\t\(secureFlag)\t\(expires)\t\(name)\t\(value)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Keychain-backed store for encrypted Bilibili, YouTube, and Douyin login sessions.
public nonisolated struct VideoAuthVaultStore: Sendable {
    private let keychain: KeychainStore
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(keychain: KeychainStore = KeychainStore()) {
        self.keychain = keychain
    }

    public func loadSession(for platform: VideoAuthPlatform) -> StoredVideoPlatformSession? {
        guard let data = try? keychain.read(platform.vaultKey), !data.isEmpty,
              let session = try? decoder.decode(StoredVideoPlatformSession.self, from: data) else {
            return nil
        }
        return session
    }

    public func status(for platform: VideoAuthPlatform) -> VideoPlatformAccountStatus {
        guard let session = loadSession(for: platform),
              VideoAuthCookieCodec.hasAuthenticatedCookies(for: platform, cookies: session.cookies) else {
            return .signedOut(platform)
        }
        return session.status
    }

    public func allStatuses() -> [VideoPlatformAccountStatus] {
        VideoAuthPlatform.allCases.map { status(for: $0) }
    }

    @discardableResult
    public func saveSession(
        platform: VideoAuthPlatform,
        cookies: [VideoCookieEntry],
        displayName: String? = nil,
        handle: String? = nil,
        avatarURL: String? = nil,
        isVIP: Bool = false,
        vipLabel: String? = nil
    ) throws -> VideoPlatformAccountStatus {
        let sanitizedCookies: [VideoCookieEntry] = cookies.compactMap { entry in
            let domain = VideoAuthCookieCodec.sanitizeToken(entry.domain.trimmingCharacters(in: .whitespacesAndNewlines))
            let name = VideoAuthCookieCodec.sanitizeToken(entry.name.trimmingCharacters(in: .whitespacesAndNewlines))
            let value = VideoAuthCookieCodec.sanitizeToken(entry.value)
            guard !domain.isEmpty, !name.isEmpty, !value.isEmpty else { return nil }
            let rawPath = VideoAuthCookieCodec.sanitizeToken(entry.path.trimmingCharacters(in: .whitespacesAndNewlines))
            return VideoCookieEntry(
                domain: domain,
                includeSubdomains: entry.includeSubdomains,
                path: rawPath.isEmpty ? "/" : rawPath,
                secure: entry.secure,
                expires: max(0, entry.expires),
                name: name,
                value: value
            )
        }
        guard VideoAuthCookieCodec.hasAuthenticatedCookies(for: platform, cookies: sanitizedCookies) else {
            throw LibraryDatabaseError("未检测到有效的 \(platform.displayName) 登录凭据，请先完成登录。")
        }

        let status = VideoPlatformAccountStatus(
            platform: platform,
            signedIn: true,
            displayName: displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
            handle: handle?.trimmingCharacters(in: .whitespacesAndNewlines),
            avatarURL: avatarURL?.trimmingCharacters(in: .whitespacesAndNewlines),
            isVIP: isVIP,
            vipLabel: vipLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
            cookieCount: sanitizedCookies.count,
            updatedAt: Date()
        )
        let payload = try encoder.encode(StoredVideoPlatformSession(status: status, cookies: sanitizedCookies))
        try keychain.save(payload, for: platform.vaultKey)
        return status
    }

    public func signOut(platform: VideoAuthPlatform) throws {
        try keychain.delete(platform.vaultKey)
    }

    public func cookieHeader(for platform: VideoAuthPlatform, host: String) -> String? {
        guard let session = loadSession(for: platform) else { return nil }
        return VideoAuthCookieCodec.buildHTTPCookieHeader(cookies: session.cookies, host: host)
    }

    public func makeEphemeralCookieFile(for platform: VideoAuthPlatform, in stagingDir: URL) throws -> EphemeralCookieFile? {
        guard let session = loadSession(for: platform),
              VideoAuthCookieCodec.hasAuthenticatedCookies(for: platform, cookies: session.cookies) else {
            return nil
        }
        return try EphemeralCookieFile(cookies: session.cookies, in: stagingDir)
    }

    /// Probes Bilibili `x/web-interface/nav` with the extracted cookies to enrich username & VIP status.
    public static func probeBilibiliAccountProfile(cookies: [VideoCookieEntry]) async -> (
        displayName: String?,
        avatarURL: String?,
        isVIP: Bool,
        vipLabel: String?
    ) {
        guard let cookieHeader = VideoAuthCookieCodec.buildHTTPCookieHeader(cookies: cookies, host: "api.bilibili.com"),
              let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            return (nil, nil, false, nil)
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["code"] as? Int) == 0,
              let dataObj = root["data"] as? [String: Any],
              (dataObj["isLogin"] as? Bool) == true else {
            return (nil, nil, false, nil)
        }
        let uname = dataObj["uname"] as? String
        let face = dataObj["face"] as? String
        let vipStatus = (dataObj["vipStatus"] as? Int) ?? 0
        let vipLabelObj = (dataObj["vip_label"] as? [String: Any])?["text"] as? String
        let isVIP = vipStatus == 1
        let vipLabel: String? = isVIP ? (vipLabelObj?.isEmpty == false ? vipLabelObj : "大会员") : nil
        return (uname, face, isVIP, vipLabel)
    }
}
