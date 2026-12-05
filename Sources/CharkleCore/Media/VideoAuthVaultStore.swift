import Darwin
import Foundation

/// Cross-platform (macOS + iOS) network safety guards for video probing, downloads, and auth checks:
/// - Rejects private/loopback/link-local/cloud-metadata IP literals and DNS-resolved addresses (SSRF defense).
/// - Blocks HTTPS -> HTTP downgrade and strips `Cookie` / `Authorization` headers across host redirects
///   so credentials such as Bilibili `SESSDATA` can never leak to third-party PCDN hosts.
public nonisolated enum VideoNetworkSafety {
    private static let forbiddenHostSuffixes = [".local", ".localhost", ".localdomain", ".internal", ".home.arpa"]

    public static func isAllowedPublicURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.user() == nil, url.password() == nil,
              let rawHost = url.host()?.lowercased(), !rawHost.isEmpty else {
            return false
        }
        let host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host.isEmpty
            || host == "localhost"
            || host == "metadata.google.internal"
            || forbiddenHostSuffixes.contains(where: { host.hasSuffix($0) }) {
            return false
        }
        if isIPAddressLiteral(host) {
            return isPublicIPAddress(host)
        }
        guard host.contains(".") else {
            return false
        }
        return true
    }

    /// Validates both URL syntax/scheme/host AND every DNS-resolved IP address via `getaddrinfo`.
    public static func validatePublicURL(_ url: URL) -> Bool {
        guard isAllowedPublicURL(url), let rawHost = url.host()?.lowercased() else {
            return false
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if isIPAddressLiteral(host) {
            return isPublicIPAddress(host)
        }
        return validateResolvedPublicHost(host)
    }

    public static func isPublicIPAddress(_ raw: String) -> Bool {
        let ip = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]%")).split(separator: "%").first.map(String.init) ?? raw
        var v4 = in_addr()
        if inet_pton(AF_INET, ip, &v4) == 1 {
            let addr = UInt32(bigEndian: v4.s_addr)
            return isPublicIPv4(addr)
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, ip, &v6) == 1 {
            return isPublicIPv6(v6)
        }
        return false
    }

    private static func isIPAddressLiteral(_ host: String) -> Bool {
        let stripped = host.split(separator: "%").first.map(String.init) ?? host
        var v4 = in_addr()
        if inet_pton(AF_INET, stripped, &v4) == 1 { return true }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, stripped, &v6) == 1 { return true }
        return false
    }

    private static func isPublicIPv4(_ addr: UInt32) -> Bool {
        let a = (addr >> 24) & 0xFF
        let b = (addr >> 16) & 0xFF
        let c = (addr >> 8) & 0xFF
        if a == 0 { return false }                             // 0.0.0.0/8 unspecified
        if a == 10 { return false }                            // 10.0.0.0/8 RFC1918
        if a == 100 && (64...127).contains(b) { return false } // 100.64.0.0/10 CGNAT
        if a == 127 { return false }                           // 127.0.0.0/8 loopback
        if a == 169 && b == 254 { return false }               // 169.254.0.0/16 link-local / cloud metadata
        if a == 172 && (16...31).contains(b) { return false }  // 172.16.0.0/12 RFC1918
        if a == 192 && b == 0 && (c == 0 || c == 2) { return false }
        if a == 192 && b == 168 { return false }               // 192.168.0.0/16 RFC1918
        if a == 198 && (b == 18 || b == 19) { return false }   // 198.18.0.0/15 benchmark
        if a >= 224 { return false }                           // multicast / reserved / broadcast
        return true
    }

    private static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        let bytes: [UInt8] = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return false }
        let allZero = bytes.allSatisfy { $0 == 0 }
        if allZero { return false } // ::
        let isLoopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        if isLoopback { return false } // ::1
        // IPv4-mapped IPv6 ::ffff:a.b.c.d
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(v4)
        }
        if (bytes[0] & 0xFE) == 0xFC { return false } // fc00::/7 unique local
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false } // fe80::/10 link-local
        if bytes[0] == 0xFF { return false } // ff00::/8 multicast
        return true
    }

    private static func validateResolvedPublicHost(_ host: String) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &result)
        guard status == 0, let first = result else {
            return false
        }
        defer { freeaddrinfo(first) }
        var sawAny = false
        var ptr: UnsafeMutablePointer<addrinfo>? = first
        while let current = ptr {
            sawAny = true
            let family = current.pointee.ai_family
            if family == AF_INET, let sa = current.pointee.ai_addr {
                let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                if !isPublicIPv4(UInt32(bigEndian: sin.sin_addr.s_addr)) {
                    return false
                }
            } else if family == AF_INET6, let sa = current.pointee.ai_addr {
                let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                if !isPublicIPv6(sin6.sin6_addr) {
                    return false
                }
            }
            ptr = current.pointee.ai_next
        }
        return sawAny
    }

    /// Evaluates a redirect target against SSRF, HTTPS downgrade, and cross-host cookie/auth stripping.
    public static func sanitizedRedirectRequest(
        originalRequest: URLRequest,
        proposedRequest: URLRequest,
        validateDNS: Bool = true
    ) -> URLRequest? {
        guard let targetURL = proposedRequest.url else { return nil }
        let isPublic = validateDNS ? validatePublicURL(targetURL) : isAllowedPublicURL(targetURL)
        guard isPublic else { return nil }

        let origScheme = originalRequest.url?.scheme?.lowercased()
        let nextScheme = targetURL.scheme?.lowercased()
        if origScheme == "https" && nextScheme != "https" {
            return nil
        }

        var next = proposedRequest
        let origHost = originalRequest.url?.host()?.lowercased()
        let nextHost = targetURL.host()?.lowercased()
        let origPort = originalRequest.url?.port
        let nextPort = targetURL.port
        if origHost != nextHost || origPort != nextPort {
            next.setValue(nil, forHTTPHeaderField: "Cookie")
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return next
    }
}

/// `URLSessionTaskDelegate` enforcing SSRF, no-HTTPS-downgrade, and cross-host Cookie stripping on redirects.
public nonisolated final class SafeVideoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public static let shared = SafeVideoRedirectDelegate()

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let original = task.originalRequest ?? task.currentRequest ?? request
        let sanitized = VideoNetworkSafety.sanitizedRedirectRequest(
            originalRequest: original,
            proposedRequest: request,
            validateDNS: true
        )
        completionHandler(sanitized)
    }
}

/// Tri-state Bilibili session verification outcome: distinguishes explicit server rejection (`-101` / `isLogin == false`)
/// from transient network errors so offline probes never wipe valid stored credentials.
public nonisolated enum BilibiliSessionVerifyOutcome: Equatable, Sendable {
    case authenticated(displayName: String?, avatarURL: String?, isVIP: Bool, vipLabel: String?)
    case unauthenticated(code: Int?)
    case networkError(String)
}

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

    /// Zero-overwrites and removes crash-leftover `.charkle-ck-*.txt` / `charkle-ck-*.txt` files on startup.
    @discardableResult
    public static func sweepStaleFiles(in directory: URL) -> Int {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return 0
        }
        var removed = 0
        for fileURL in entries {
            let name = fileURL.lastPathComponent
            guard (name.hasPrefix(".charkle-ck-") || name.hasPrefix("charkle-ck-")),
                  name.hasSuffix(".txt") else { continue }
            if let handle = try? FileHandle(forUpdating: fileURL) {
                if let size = try? handle.seekToEnd(), size > 0 {
                    try? handle.seek(toOffset: 0)
                    let zeros = Data(repeating: 0, count: Int(min(size, 1_048_576)))
                    try? handle.write(contentsOf: zeros)
                    try? handle.synchronize()
                }
                try? handle.close()
            }
            if (try? FileManager.default.removeItem(at: fileURL)) != nil {
                removed += 1
            }
        }
        return removed
    }
}

/// Pure cookie sanitization, authentication detection, HTTP header building, and Netscape encoding.
public nonisolated enum VideoAuthCookieCodec {
    /// Strips ALL ASCII/Unicode control characters (`0x00...0x1F`, `0x7F`, generalCategory `.control`)
    /// so cookie headers and Netscape files cannot be injected.
    public static func sanitizeToken(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v >= 0x20 && v != 0x7F && scalar.properties.generalCategory != .control
        })
    }

    public static func hasAuthenticatedCookies(
        for platform: VideoAuthPlatform,
        cookies: [VideoCookieEntry],
        nowUnix: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> Bool {
        func hasNonEmpty(_ name: String) -> Bool {
            cookies.contains { entry in
                if entry.expires > 0 && entry.expires < nowUnix { return false }
                return entry.name == name && !entry.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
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

    public static func cookieDomainMatchesHost(
        _ cookieDomain: String,
        host: String,
        includeSubdomains: Bool = true
    ) -> Bool {
        let trimmed = cookieDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowsSubdomains = includeSubdomains || trimmed.hasPrefix(".")
        let cleanDomain = trimmed.drop(while: { $0 == "." }).lowercased()
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanDomain.isEmpty, !cleanHost.isEmpty else { return false }
        if cleanHost == cleanDomain { return true }
        guard allowsSubdomains else { return false }
        return cleanHost.hasSuffix("." + cleanDomain)
    }

    public static func cookiePathMatches(_ cookiePath: String, requestPath: String = "/") -> Bool {
        let normalizedCookie = cookiePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedCookie.isEmpty, normalizedCookie != "/" else { return true }
        let req = requestPath.isEmpty ? "/" : requestPath
        if req == normalizedCookie { return true }
        if normalizedCookie.hasSuffix("/") {
            return req.hasPrefix(normalizedCookie)
        }
        return req.hasPrefix(normalizedCookie + "/")
    }

    public static func filterCookies(
        _ cookies: [VideoCookieEntry],
        for platform: VideoAuthPlatform,
        dropExpired: Bool = false,
        nowUnix: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> [VideoCookieEntry] {
        cookies.filter { entry in
            if dropExpired && entry.expires > 0 && entry.expires < nowUnix { return false }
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
        requestPath: String = "/",
        nowUnix: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> String? {
        var pairs: [String] = []
        var seen = Set<String>()
        for entry in cookies {
            if entry.expires > 0 && entry.expires < nowUnix { continue }
            guard cookieDomainMatchesHost(entry.domain, host: host, includeSubdomains: entry.includeSubdomains) else { continue }
            guard cookiePathMatches(entry.path, requestPath: requestPath) else { continue }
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
        let nowUnix = Int64(Date().timeIntervalSince1970)
        let sanitizedCookies: [VideoCookieEntry] = cookies.compactMap { entry in
            if entry.expires > 0 && entry.expires < nowUnix { return nil }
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
        guard VideoAuthCookieCodec.hasAuthenticatedCookies(for: platform, cookies: sanitizedCookies, nowUnix: nowUnix) else {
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

    func cookieHeader(for platform: VideoAuthPlatform, requestURL: URL) -> String? {
        Self.cookieHeader(for: platform, requestURL: requestURL) {
            loadSession(for: platform)?.cookies ?? []
        }
    }

    static func cookieHeader(
        for platform: VideoAuthPlatform, requestURL: URL, loadCookies: () -> [VideoCookieEntry]
    ) -> String? {
        guard requestURL.scheme?.lowercased() == "https", let host = requestURL.host(),
              platform.cookieDomains.contains(where: { VideoAuthCookieCodec.cookieDomainMatchesHost($0, host: host) }) else {
            return nil
        }
        return VideoAuthCookieCodec.buildHTTPCookieHeader(
            cookies: VideoAuthCookieCodec.filterCookies(loadCookies(), for: platform),
            host: host, requestPath: requestURL.path(percentEncoded: true)
        )
    }

    public func makeEphemeralCookieFile(for platform: VideoAuthPlatform, in stagingDir: URL) throws -> EphemeralCookieFile? {
        guard let session = loadSession(for: platform),
              VideoAuthCookieCodec.hasAuthenticatedCookies(for: platform, cookies: session.cookies) else {
            return nil
        }
        return try EphemeralCookieFile(cookies: session.cookies, in: stagingDir)
    }

    private static let authVerifySession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        return URLSession(configuration: cfg, delegate: SafeVideoRedirectDelegate.shared, delegateQueue: nil)
    }()

    /// Tri-state parser for Bilibili `x/web-interface/nav` JSON payload (unit-testable offline).
    public static func parseBilibiliNavVerifyPayload(_ data: Data) -> BilibiliSessionVerifyOutcome {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .networkError("无法解析 Bilibili 账号校验响应")
        }
        let code = root["code"] as? Int
        if code == -101 {
            return .unauthenticated(code: -101)
        }
        guard code == 0, let dataObj = root["data"] as? [String: Any] else {
            return .networkError("Bilibili 接口返回异常状态码 (\(code.map(String.init) ?? "unknown"))")
        }
        guard (dataObj["isLogin"] as? Bool) == true else {
            return .unauthenticated(code: code)
        }
        let uname = dataObj["uname"] as? String
        let face = dataObj["face"] as? String
        let vipStatus = (dataObj["vipStatus"] as? Int) ?? 0
        let vipLabelObj = (dataObj["vip_label"] as? [String: Any])?["text"] as? String
        let isVIP = vipStatus == 1
        let vipLabel: String? = isVIP ? (vipLabelObj?.isEmpty == false ? vipLabelObj : "大会员") : nil
        return .authenticated(displayName: uname, avatarURL: face, isVIP: isVIP, vipLabel: vipLabel)
    }

    /// Tri-state live verification against Bilibili `x/web-interface/nav`:
    /// distinguishes server-confirmed logout (`-101` / `isLogin == false`) from transient network errors.
    public static func verifyBilibiliSession(cookies: [VideoCookieEntry]) async -> BilibiliSessionVerifyOutcome {
        guard let cookieHeader = VideoAuthCookieCodec.buildHTTPCookieHeader(
            cookies: cookies,
            host: "api.bilibili.com",
            requestPath: "/x/web-interface/nav"
        ) else {
            return .unauthenticated(code: nil)
        }
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            return .networkError("无效的 Bilibili 校验地址")
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        do {
            let (data, resp) = try await authVerifySession.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return .networkError("Bilibili 校验接口 HTTP 状态异常")
            }
            return parseBilibiliNavVerifyPayload(data)
        } catch {
            return .networkError(error.localizedDescription)
        }
    }

    /// Probes Bilibili `x/web-interface/nav` with the extracted cookies to enrich username & VIP status.
    public static func probeBilibiliAccountProfile(cookies: [VideoCookieEntry]) async -> (
        displayName: String?,
        avatarURL: String?,
        isVIP: Bool,
        vipLabel: String?
    ) {
        switch await verifyBilibiliSession(cookies: cookies) {
        case .authenticated(let displayName, let avatarURL, let isVIP, let vipLabel):
            return (displayName, avatarURL, isVIP, vipLabel)
        case .unauthenticated, .networkError:
            return (nil, nil, false, nil)
        }
    }
}
