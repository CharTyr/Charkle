import CryptoKit
import Foundation

public nonisolated struct VideoDownloadToolchainStatus: Codable, Hashable, Sendable {
    public var ytDlpInstalled: Bool
    public var ytDlpPath: String?
    public var ytDlpVersion: String?
    public var ffmpegInstalled: Bool
    public var ffmpegPath: String?
    public var ffmpegVersion: String?
    public var jsRuntime: String?
    public var readyForHighRes: Bool
    public var installDir: String

    public init(
        ytDlpInstalled: Bool = false,
        ytDlpPath: String? = nil,
        ytDlpVersion: String? = nil,
        ffmpegInstalled: Bool = false,
        ffmpegPath: String? = nil,
        ffmpegVersion: String? = nil,
        jsRuntime: String? = nil,
        readyForHighRes: Bool = false,
        installDir: String = ""
    ) {
        self.ytDlpInstalled = ytDlpInstalled
        self.ytDlpPath = ytDlpPath
        self.ytDlpVersion = ytDlpVersion
        self.ffmpegInstalled = ffmpegInstalled
        self.ffmpegPath = ffmpegPath
        self.ffmpegVersion = ffmpegVersion
        self.jsRuntime = jsRuntime
        self.readyForHighRes = readyForHighRes
        self.installDir = installDir
    }
}

public nonisolated struct VideoToolInstallProgress: Codable, Hashable, Sendable {
    public var tool: String
    public var phase: String
    public var message: String
    public var downloadedBytes: Int64
    public var totalBytes: Int64
    public var fraction: Double

    public init(
        tool: String,
        phase: String,
        message: String,
        downloadedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        fraction: Double = 0
    ) {
        self.tool = tool
        self.phase = phase
        self.message = message
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
        self.fraction = fraction
    }
}

public nonisolated struct VideoToolsInstallResult: Codable, Hashable, Sendable {
    public var toolchain: VideoDownloadToolchainStatus
    public var ytDlpVersion: String?
    public var ffmpegVersion: String?

    public init(
        toolchain: VideoDownloadToolchainStatus,
        ytDlpVersion: String? = nil,
        ffmpegVersion: String? = nil
    ) {
        self.toolchain = toolchain
        self.ytDlpVersion = ytDlpVersion
        self.ffmpegVersion = ffmpegVersion
    }
}

public nonisolated struct GitHubToolReleaseAsset: Codable, Hashable, Sendable {
    public var name: String
    public var browserDownloadURL: String
    public var digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case digest
    }

    public init(name: String, browserDownloadURL: String, digest: String? = nil) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.digest = digest
    }
}

private nonisolated struct GitHubToolReleaseResponse: Codable {
    let tagName: String?
    let assets: [GitHubToolReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case assets
    }
}

/// Managed macOS video download toolchain (`yt-dlp` + `ffmpeg` + JS runtime detection)
/// with official HTTPS GitHub Releases download, SHA-256 verification, Mach-O/script header check,
/// Zip-Slip path guard, and atomic installation into `<AppSupport>/Charkle/bin`.
public nonisolated enum VideoToolchainManager {
    public static let ytDlpOwner = "yt-dlp"
    public static let ytDlpRepo = "yt-dlp"
    public static let ffmpegOwner = "yt-dlp"
    public static let ffmpegRepo = "FFmpeg-Builds"

    public static func defaultManagedBinDirectory() -> URL {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        return base
            .appending(path: "Charkle", directoryHint: .isDirectory)
            .appending(path: "bin", directoryHint: .isDirectory)
    }

    public static func isHTTPSURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased() else {
            return false
        }
        return scheme == "https"
    }

    /// Rejects Zip-Slip traversal paths (`..`, absolute paths, backslashes, NUL bytes).
    public static func isSafeArchiveEntryPath(_ entryPath: String) -> Bool {
        let trimmed = entryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("\0"),
              !trimmed.contains("\\") else {
            return false
        }
        let parts = trimmed.split(separator: "/")
        return !parts.contains("..") && !parts.contains(".")
    }

    /// Verifies that a downloaded binary is a valid macOS Mach-O (64/32/Fat) executable or `#!` script.
    public static func isValidMacOSExecutableHeader(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        let b3 = data[data.startIndex + 3]
        // `#!` script shebang
        if b0 == 0x23 && b1 == 0x21 { return true }
        // Mach-O 64-bit / 32-bit / Universal Fat magic bytes
        let magic = (UInt32(b0) << 24) | (UInt32(b1) << 16) | (UInt32(b2) << 8) | UInt32(b3)
        switch magic {
        case 0xCFFAEDFE, 0xFEEDFACF, 0xCEFAEDFE, 0xFEEDFACE, 0xCAFEBABE, 0xBEBAFECA, 0xCAFEBABF, 0xBFBAFECA:
            return true
        default:
            return false
        }
    }

    public static func extractSHA256FromDigest(_ digest: String?) -> String? {
        guard let raw = digest?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return nil }
        let hex = raw.hasPrefix("sha256:") ? String(raw.dropFirst("sha256:".count)) : raw
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return hex
    }

    public static func extractSHA256(fromSumsText text: String, assetName: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).lowercased()
            guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { continue }
            let rawName = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            let baseName = (rawName as NSString).lastPathComponent
            if rawName == assetName || baseName == assetName {
                return hash
            }
        }
        return nil
    }

    public static func verifySHA256(data: Data, expectedHex: String) -> Bool {
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return actual.caseInsensitiveCompare(expectedHex.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    /// Selects the official macOS universal `yt-dlp_macos` standalone release asset over HTTPS.
    public static func selectMacOSYtDlpAsset(from assets: [GitHubToolReleaseAsset]) -> GitHubToolReleaseAsset? {
        if let exact = assets.first(where: {
            $0.name.caseInsensitiveCompare("yt-dlp_macos") == .orderedSame && isHTTPSURL($0.browserDownloadURL)
        }) {
            return exact
        }
        return assets.first(where: {
            $0.name.caseInsensitiveCompare("yt-dlp") == .orderedSame && isHTTPSURL($0.browserDownloadURL)
        })
    }

    /// Selects an official macOS static FFmpeg release archive matching the host CPU architecture over HTTPS.
    public static func selectMacOSFFmpegAsset(
        from assets: [GitHubToolReleaseAsset],
        preferArm64: Bool = {
            #if arch(arm64)
            true
            #else
            false
            #endif
        }()
    ) -> GitHubToolReleaseAsset? {
        let archToken = preferArm64 ? "arm64" : "64"
        var best: (score: Int, asset: GitHubToolReleaseAsset)?
        for asset in assets {
            let lower = asset.name.lowercased()
            guard isHTTPSURL(asset.browserDownloadURL),
                  (lower.hasSuffix(".zip") || lower.hasSuffix(".tar.xz") || lower.hasSuffix(".tar.gz")),
                  (lower.contains("macos") || lower.contains("darwin") || lower.contains("osx")),
                  !lower.contains("shared"),
                  !lower.contains("win64"),
                  !lower.contains("linux") else {
                continue
            }
            var score = 10
            if preferArm64 && lower.contains("arm64") { score += 50 }
            if !preferArm64 && (lower.contains("x86_64") || lower.contains("amd64") || lower.contains("macos64")) { score += 50 }
            if lower.contains(archToken) { score += 15 }
            if lower.contains("lgpl") { score += 20 }
            if lower.hasSuffix(".zip") { score += 10 }
            if best == nil || score > best!.score {
                best = (score, asset)
            }
        }
        return best?.asset
    }

    // MARK: - Binary Probing

    public static func findBinary(named name: String, managedBinDir: URL = defaultManagedBinDirectory()) -> URL? {
        #if os(macOS)
        let managed = managedBinDir.appending(path: name)
        if FileManager.default.isExecutableFile(atPath: managed.path) {
            return managed
        }
        var searchDirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/opt/local/bin",
            "/usr/bin"
        ]
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":").map(String.init) where !dir.isEmpty {
                if !searchDirs.contains(dir) {
                    searchDirs.append(dir)
                }
            }
        }
        for dir in searchDirs {
            let candidate = URL(fileURLWithPath: dir, isDirectory: true).appending(path: name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        #endif
        return nil
    }

    public static func findYtDlpBinary(managedBinDir: URL = defaultManagedBinDirectory()) -> URL? {
        findBinary(named: "yt-dlp", managedBinDir: managedBinDir)
    }

    public static func findFFmpegBinary(managedBinDir: URL = defaultManagedBinDirectory()) -> URL? {
        findBinary(named: "ffmpeg", managedBinDir: managedBinDir)
    }

    public static func findJSRuntime(managedBinDir: URL = defaultManagedBinDirectory()) -> (kind: String, url: URL)? {
        if let deno = findBinary(named: "deno", managedBinDir: managedBinDir) {
            return ("deno", deno)
        }
        if let node = findBinary(named: "node", managedBinDir: managedBinDir) {
            return ("node", node)
        }
        return nil
    }

    public static func probeToolchain(managedBinDir: URL = defaultManagedBinDirectory()) -> VideoDownloadToolchainStatus {
        #if os(macOS)
        let ytDlp = findYtDlpBinary(managedBinDir: managedBinDir)
        let ffmpeg = findFFmpegBinary(managedBinDir: managedBinDir)
        let jsRuntime = findJSRuntime(managedBinDir: managedBinDir)?.kind

        let ytVer = ytDlp.flatMap { runVersionProbe(binary: $0, args: ["--version"]) }.map { String($0.prefix(32)) }
        let ffVer = ffmpeg.flatMap { runVersionProbe(binary: $0, args: ["-version"]) }.map(parseFFmpegVersionLine)

        return VideoDownloadToolchainStatus(
            ytDlpInstalled: ytDlp != nil,
            ytDlpPath: ytDlp?.path,
            ytDlpVersion: ytVer,
            ffmpegInstalled: ffmpeg != nil,
            ffmpegPath: ffmpeg?.path,
            ffmpegVersion: ffVer,
            jsRuntime: jsRuntime,
            readyForHighRes: ytDlp != nil && ffmpeg != nil,
            installDir: managedBinDir.path
        )
        #else
        return VideoDownloadToolchainStatus(installDir: managedBinDir.path)
        #endif
    }

    private static func parseFFmpegVersionLine(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("ffmpeg version ") {
            let rest = trimmed.dropFirst("ffmpeg version ".count)
            if let token = rest.split(whereSeparator: \.isWhitespace).first {
                return String(token)
            }
        }
        return String(trimmed.prefix(40))
    }

    #if os(macOS)
    private static func runVersionProbe(binary: URL, args: [String]) -> String? {
        let proc = Process()
        proc.executableURL = binary
        proc.arguments = args
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return nil
        }
        let deadline = Date().addingTimeInterval(3.0)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.025)
        }
        if proc.isRunning {
            proc.terminate()
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
    }
    #endif

    // MARK: - Verified On-Demand Installation (macOS)

    public static func installToolchain(
        managedBinDir: URL = defaultManagedBinDirectory(),
        installYtDlp: Bool = true,
        installFFmpeg: Bool = true,
        onProgress: (@Sendable (VideoToolInstallProgress) -> Void)? = nil
    ) async throws -> VideoToolsInstallResult {
        #if os(macOS)
        try FileManager.default.createDirectory(at: managedBinDir, withIntermediateDirectories: true)

        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.timeoutIntervalForRequest = 30
        sessionCfg.timeoutIntervalForResource = 300
        let session = URLSession(configuration: sessionCfg)
        defer { session.invalidateAndCancel() }

        if installYtDlp {
            onProgress?(VideoToolInstallProgress(
                tool: "yt-dlp",
                phase: "fetching",
                message: "正在查询 yt-dlp 官方最新版本…",
                fraction: 0.1
            ))
            let release = try await fetchLatestGitHubRelease(owner: ytDlpOwner, repo: ytDlpRepo, session: session)
            guard let asset = selectMacOSYtDlpAsset(from: release.assets),
                  let downloadURL = URL(string: asset.browserDownloadURL) else {
                throw LibraryDatabaseError("未在 yt-dlp 官方发布页找到 macOS 可执行文件。")
            }
            var expectedSHA = extractSHA256FromDigest(asset.digest)
            if expectedSHA == nil,
               let sumsAsset = release.assets.first(where: {
                   $0.name == "SHA2-256SUMS" && isHTTPSURL($0.browserDownloadURL)
               }),
               let sumsURL = URL(string: sumsAsset.browserDownloadURL),
               let (sumsData, _) = try? await session.data(from: sumsURL),
               let sumsText = String(data: sumsData, encoding: .utf8) {
                expectedSHA = extractSHA256(fromSumsText: sumsText, assetName: asset.name)
            }
            guard let expectedSHA else {
                throw LibraryDatabaseError("无法获取 yt-dlp 官方 SHA-256 校验值，已中止安装。")
            }

            onProgress?(VideoToolInstallProgress(
                tool: "yt-dlp",
                phase: "downloading",
                message: "正在下载 yt-dlp (\(release.tagName ?? "latest"))…",
                fraction: 0.35
            ))
            let (binaryData, resp) = try await session.data(from: downloadURL)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  binaryData.count > 1024, binaryData.count <= 96 * 1_048_576 else {
                throw LibraryDatabaseError("yt-dlp 下载响应异常或大小超出安全上限。")
            }
            guard verifySHA256(data: binaryData, expectedHex: expectedSHA) else {
                throw LibraryDatabaseError("yt-dlp SHA-256 校验失败，已拒绝写入。")
            }
            guard isValidMacOSExecutableHeader(binaryData) else {
                throw LibraryDatabaseError("yt-dlp 文件头不是有效的 macOS 可执行格式。")
            }

            let tmp = managedBinDir.appending(path: ".yt-dlp.tmp.\(UUID().uuidString)")
            try binaryData.write(to: tmp, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: tmp.path)
            let dest = managedBinDir.appending(path: "yt-dlp")
            if FileManager.default.fileExists(atPath: dest.path) {
                _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: dest)
            }
            onProgress?(VideoToolInstallProgress(
                tool: "yt-dlp",
                phase: "done",
                message: "yt-dlp 安装完成",
                fraction: 0.55
            ))
        }

        if installFFmpeg && findFFmpegBinary(managedBinDir: managedBinDir) == nil {
            onProgress?(VideoToolInstallProgress(
                tool: "ffmpeg",
                phase: "fetching",
                message: "正在查询 FFmpeg 官方 macOS 构建…",
                fraction: 0.65
            ))
            let release = try await fetchLatestGitHubRelease(owner: ffmpegOwner, repo: ffmpegRepo, session: session)
            if let asset = selectMacOSFFmpegAsset(from: release.assets),
               let downloadURL = URL(string: asset.browserDownloadURL) {
                var expectedSHA = extractSHA256FromDigest(asset.digest)
                if expectedSHA == nil,
                   let sumsAsset = release.assets.first(where: {
                       ($0.name.lowercased().contains("sha256") || $0.name == "checksums.sha256")
                           && isHTTPSURL($0.browserDownloadURL)
                   }),
                   let sumsURL = URL(string: sumsAsset.browserDownloadURL),
                   let (sumsData, _) = try? await session.data(from: sumsURL),
                   let sumsText = String(data: sumsData, encoding: .utf8) {
                    expectedSHA = extractSHA256(fromSumsText: sumsText, assetName: asset.name)
                }
                guard let expectedSHA else {
                    throw LibraryDatabaseError("未找到 FFmpeg 官方 SHA-256 校验值；请通过 Homebrew 安装（brew install ffmpeg）。")
                }
                onProgress?(VideoToolInstallProgress(
                    tool: "ffmpeg",
                    phase: "downloading",
                    message: "正在下载 FFmpeg…",
                    fraction: 0.8
                ))
                let (archiveData, resp) = try await session.data(from: downloadURL)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      archiveData.count <= 260 * 1_048_576 else {
                    throw LibraryDatabaseError("FFmpeg 下载失败或文件超出安全上限。")
                }
                guard verifySHA256(data: archiveData, expectedHex: expectedSHA) else {
                    throw LibraryDatabaseError("FFmpeg SHA-256 校验失败，已中止安装。")
                }
                try extractAndInstallFFmpegArchive(
                    archiveData: archiveData,
                    archiveName: asset.name,
                    into: managedBinDir
                )
            } else {
                throw LibraryDatabaseError(
                    "yt-dlp/FFmpeg-Builds 当前未提供 macOS 预编译包；请在终端执行 `brew install ffmpeg`，安装后 Charkle 将自动识别。"
                )
            }
        }

        let finalStatus = probeToolchain(managedBinDir: managedBinDir)
        onProgress?(VideoToolInstallProgress(
            tool: "toolchain",
            phase: "done",
            message: finalStatus.readyForHighRes ? "高清下载工具链已就绪" : "工具链状态已更新",
            fraction: 1.0
        ))
        return VideoToolsInstallResult(
            toolchain: finalStatus,
            ytDlpVersion: finalStatus.ytDlpVersion,
            ffmpegVersion: finalStatus.ffmpegVersion
        )
        #else
        throw LibraryDatabaseError("当前平台不支持安装桌面下载工具链。")
        #endif
    }

    #if os(macOS)
    private static func fetchLatestGitHubRelease(
        owner: String,
        repo: String,
        session: URLSession
    ) async throws -> GitHubToolReleaseResponse {
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else {
            throw LibraryDatabaseError("无效的 GitHub Releases 地址。")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Charkle-macOS/1.5", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LibraryDatabaseError("无法连接 GitHub Releases（\(owner)/\(repo)）。")
        }
        return try JSONDecoder().decode(GitHubToolReleaseResponse.self, from: data)
    }

    private static func extractAndInstallFFmpegArchive(
        archiveData: Data,
        archiveName: String,
        into managedBinDir: URL
    ) throws {
        let staging = FileManager.default.temporaryDirectory
            .appending(path: "charkle-ffmpeg-install-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let archivePath = staging.appending(path: archiveName)
        try archiveData.write(to: archivePath, options: .atomic)

        let listProc = Process()
        let listPipe = Pipe()
        let lower = archiveName.lowercased()
        if lower.hasSuffix(".zip") {
            listProc.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
            listProc.arguments = ["-1", archivePath.path]
        } else {
            listProc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            listProc.arguments = ["-tf", archivePath.path]
        }
        listProc.standardOutput = listPipe
        listProc.standardError = FileHandle.nullDevice
        try listProc.run()
        listProc.waitUntilExit()
        guard listProc.terminationStatus == 0 else {
            throw LibraryDatabaseError("无法校验 FFmpeg 压缩包目录结构。")
        }
        let entries = String(data: listPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .split(whereSeparator: \.isNewline)
            .map(String.init) ?? []
        for entry in entries where !entry.isEmpty {
            guard isSafeArchiveEntryPath(entry) else {
                throw LibraryDatabaseError("检测到不安全的压缩包路径（Zip-Slip 防护已拦截）：\(entry)")
            }
        }

        let extractDir = staging.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let unpack = Process()
        if lower.hasSuffix(".zip") {
            unpack.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unpack.arguments = ["-q", archivePath.path, "-d", extractDir.path]
        } else {
            unpack.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            unpack.arguments = ["-xf", archivePath.path, "-C", extractDir.path]
        }
        unpack.standardOutput = FileHandle.nullDevice
        unpack.standardError = FileHandle.nullDevice
        try unpack.run()
        unpack.waitUntilExit()
        guard unpack.terminationStatus == 0 else {
            throw LibraryDatabaseError("解压 FFmpeg 压缩包失败。")
        }

        var foundFFmpeg: URL?
        if let enumerator = FileManager.default.enumerator(at: extractDir, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "ffmpeg" {
                let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                if vals?.isRegularFile == true {
                    foundFFmpeg = fileURL
                    break
                }
            }
        }
        guard let binaryURL = foundFFmpeg else {
            throw LibraryDatabaseError("解压后的压缩包中未找到 ffmpeg 可执行文件。")
        }
        let binaryData = try Data(contentsOf: binaryURL)
        guard isValidMacOSExecutableHeader(binaryData) else {
            throw LibraryDatabaseError("提取的 ffmpeg 文件头无效。")
        }
        let tmp = managedBinDir.appending(path: ".ffmpeg.tmp.\(UUID().uuidString)")
        try binaryData.write(to: tmp, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: tmp.path)
        let dest = managedBinDir.appending(path: "ffmpeg")
        if FileManager.default.fileExists(atPath: dest.path) {
            _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: dest)
        }
    }
    #endif
}
