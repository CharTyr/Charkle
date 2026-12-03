import Foundation

/// Structured, UI-agnostic startup error classification for blocking library recovery (R2 / D1 / D5 / C6).
public struct LibraryOpenFailure: Sendable, Equatable {
    public static let canonicalTitle = "无法打开素材库"

    public let title: String
    public let detail: String
    public let technicalDetails: String
    public let libraryDirectory: URL
    public let databaseURL: URL
    public let storageKindLabel: String
    public let failedAt: Date

    public init(
        title: String = Self.canonicalTitle,
        detail: String,
        technicalDetails: String,
        libraryDirectory: URL,
        databaseURL: URL,
        storageKindLabel: String = "本机应用存储",
        failedAt: Date = Date()
    ) {
        self.title = title
        self.detail = detail
        self.technicalDetails = technicalDetails
        self.libraryDirectory = libraryDirectory
        self.databaseURL = databaseURL
        self.storageKindLabel = storageKindLabel
        self.failedAt = failedAt
    }

    public static func classify(
        error: any Error,
        libraryDirectory: URL,
        storageKindLabel: String = "本机应用存储",
        failedAt: Date = Date()
    ) -> LibraryOpenFailure {
        let dbURL = CharkleEngineFactory.databaseFileURL(in: libraryDirectory)
        let raw = buildRawTechnicalSummary(from: error)
        let detail = classifyDetail(rawMessage: raw, error: error)
        let sanitized = sanitizeTechnicalDetails(raw)
        return LibraryOpenFailure(
            title: Self.canonicalTitle,
            detail: detail,
            technicalDetails: sanitized,
            libraryDirectory: libraryDirectory,
            databaseURL: dbURL,
            storageKindLabel: storageKindLabel,
            failedAt: failedAt
        )
    }

    /// Plain-text diagnostic bundle copied to the pasteboard by the mobile D5 action
    /// "复制路径与错误信息" (never includes credentials, tokens, or stack traces).
    public func diagnosticCopyText() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let timestamp = formatter.string(from: failedAt)
        return [
            title,
            "原因：\(detail)",
            "存储位置：\(storageKindLabel)",
            "素材库目录：\(libraryDirectory.path)",
            "数据库文件：\(databaseURL.path)",
            "技术详情：\(technicalDetails)",
            "时间：\(timestamp)"
        ].joined(separator: "\n")
    }

    public static func classifyDetail(rawMessage: String, error: (any Error)? = nil) -> String {
        let lower = rawMessage.lowercased()
        let nsError = error.map { $0 as NSError }

        // 1. Newer schema version created by a newer Charkle build
        if lower.contains("requires a newer version")
            || lower.contains("library schema")
            || lower.contains("newer version of charkle") {
            return "素材库由更新版本的 Charkle 创建，请升级应用后再打开。"
        }

        // 2. Out of disk space
        let isDiskFull = (nsError?.domain == NSCocoaErrorDomain && nsError?.code == NSFileWriteOutOfSpaceError)
            || (nsError?.domain == NSPOSIXErrorDomain && nsError?.code == Int(ENOSPC))
        if isDiskFull
            || lower.contains("sqlite_full")
            || lower.contains("database or disk is full")
            || lower.contains("disk full")
            || lower.contains("no space left") {
            return "设备可用存储空间不足，无法打开素材库。"
        }

        // 3. Read-only / missing write permission
        let isPOSIXPermission = nsError?.domain == NSPOSIXErrorDomain
            && (nsError?.code == Int(EACCES) || nsError?.code == Int(EPERM) || nsError?.code == Int(EROFS))
        let isCocoaPermission = nsError?.domain == NSCocoaErrorDomain
            && (nsError?.code == NSFileWriteNoPermissionError
                || nsError?.code == NSFileReadNoPermissionError
                || nsError?.code == NSFileWriteVolumeReadOnlyError)
        if isPOSIXPermission
            || isCocoaPermission
            || lower.contains("sqlite_readonly")
            || lower.contains("readonly")
            || lower.contains("read-only")
            || lower.contains("permission")
            || lower.contains("operation not permitted")
            || lower.contains("access denied")
            || lower.contains("unable to open database file") {
            return "素材库目录或数据库文件没有写入权限。"
        }

        // 4. Database corruption / invalid file header
        if lower.contains("sqlite_corrupt")
            || lower.contains("sqlite_notadb")
            || lower.contains("not a database")
            || lower.contains("malformed")
            || lower.contains("corrupt")
            || lower.contains("disk i/o error")
            || lower.contains("ioerr") {
            return "素材库数据库文件可能已损坏，请检查设备备份或存储状态后再试。"
        }

        // 5. Database locked / busy
        if lower.contains("sqlite_busy")
            || lower.contains("sqlite_locked")
            || lower.contains("database is locked")
            || lower.contains("database table is locked")
            || lower.contains("busy") {
            return "素材库正被其他任务占用，请稍后重试。"
        }

        return "无法打开本地素材库，请检查设备存储状态后重试。"
    }

    private static func buildRawTechnicalSummary(from error: any Error) -> String {
        let localized = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let nsError = error as NSError
        let base = localized.isEmpty ? String(describing: error) : localized
        if !nsError.domain.isEmpty,
           nsError.domain != "CharkleCore.LibraryDatabaseError",
           !base.contains(nsError.domain) {
            return "\(base) (\(nsError.domain) code \(nsError.code))"
        }
        return base
    }

    public static func sanitizeTechnicalDetails(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return "未知底层错误"
        }

        let patterns: [(String, String)] = [
            (#"(?i)bearer\s+[A-Za-z0-9._\-+/=]+"#, "Bearer [REDACTED]"),
            (#"(?i)(api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|password|authorization)\s*[:=]\s*[^\s,;\"']+"#, "$1=[REDACTED]"),
            (#"\b(?:sk|ghp|gho|ghu|ghs|AIza)[A-Za-z0-9_\-]{12,}\b"#, "[REDACTED]")
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
            }
        }

        // Strip stack trace lines if any runtime error included raw call frames
        let filteredLines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("0x") && !$0.hasPrefix("#0 ") }
        var joined = filteredLines.joined(separator: "\n")
        if joined.isEmpty {
            joined = "未知底层错误"
        }
        if joined.count > 600 {
            joined = String(joined.prefix(600)) + "…"
        }
        return joined
    }
}
