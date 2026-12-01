import CharkleCore
import Foundation

/// Video studio support: clip keyframes, platform sign-in (Keychain-only cookies) and quality probing.
extension MobileAppStore {
    // MARK: - Clip Keyframes

    /// Local keyframe for a clip, or `nil` when this device has none (clips synced from other devices).
    func clipThumbnailURL(assetID: UUID, clipID: UUID) async -> URL? {
        await engine.clipThumbnailURL(assetID: assetID, clipID: clipID)
    }

    // MARK: - Video Platform Accounts

    func videoAuthStatus(for platform: VideoAuthPlatform) -> VideoPlatformAccountStatus {
        videoAuthStatuses.first(where: { $0.platform == platform }) ?? VideoPlatformAccountStatus(platform: platform)
    }

    func refreshVideoAuthStatuses() async {
        videoAuthStatuses = await engine.videoAuthStatuses()
    }

    /// Saves cookies captured from the official login page (already filtered to the platform's domains).
    func saveVideoPlatformSession(
        platform: VideoAuthPlatform,
        cookies: [VideoCookieEntry]
    ) async throws -> VideoPlatformAccountStatus {
        isUpdatingVideoAuth = true
        defer { isUpdatingVideoAuth = false }
        let status = try await engine.saveVideoPlatformSession(platform: platform, cookies: cookies)
        await refreshVideoAuthStatuses()
        let label = status.displayName.flatMap { $0.isEmpty ? nil : "（\($0)）" } ?? ""
        MobileHaptics.success()
        showToast("已保存 \(platform.displayName) 登录凭据\(label)", tone: .success)
        return status
    }

    func signOutVideoPlatform(_ platform: VideoAuthPlatform) async {
        isUpdatingVideoAuth = true
        defer { isUpdatingVideoAuth = false }
        do {
            _ = try await engine.signOutVideoPlatform(platform)
            await refreshVideoAuthStatuses()
            MobileHaptics.light()
            showToast("已退出 \(platform.displayName) 登录", tone: .info)
        } catch {
            MobileHaptics.error()
            showToast("退出失败：\(error.localizedDescription)", tone: .error)
        }
    }

    // MARK: - Quality Probing

    func probeBookmarkVideoDownloadOptions(assetID: UUID) async throws -> VideoDownloadProbeResult {
        try await engine.probeBookmarkVideoDownloadOptions(assetID: assetID)
    }
}

extension VideoPlatformAccountStatus {
    /// One-line account summary for settings rows and the download sheet.
    var mobileSummary: String {
        guard signedIn else { return "未登录，登录可解锁更高清晰度与受限视频" }
        var parts: [String] = [displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "已登录"]
        if isVIP {
            parts.append(vipLabel ?? "大会员")
        }
        parts.append("钥匙串加密保存")
        return parts.joined(separator: " / ")
    }
}
