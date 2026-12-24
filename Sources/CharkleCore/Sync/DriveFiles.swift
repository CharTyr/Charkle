import CryptoKit
import Darwin
import Foundation
import os
import UniformTypeIdentifiers

/// Internal capability implemented by path-based transports (`MountedVolumeTransport`,
/// `ICloudDriveTransport`, `WebDAVTransport`) to atomically swap a verified staged replacement file
/// onto its target path with zero disappearance window.
protocol AtomicStagedReplaceTransport: DriveTransport {
    func replaceFileAtomically(
        stagedFileID: String,
        toParentID: String,
        targetName: String
    ) async throws -> RemoteDriveFile
}

nonisolated enum DriveFiles {
    static let rootID = "root"

    static func validateName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw DriveTransportError.invalidResponse("Invalid Drive file name.")
        }
    }

    static func sanitizedFileName(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "Untitled"
        }
        return cleaned
    }

    static func mimeType(for url: URL) -> String {
        let ext = url.pathExtension
        if !ext.isEmpty, let mime = UTType(filenameExtension: ext)?.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }

    static func stableUUID(_ key: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Streams raw file bytes using plain POSIX `open(O_WRONLY | O_CREAT | O_TRUNC)` without
    /// `O_EXCL` or `copyfile(3)` metadata/xattr copying.
    ///
    /// Crucial for `rclone nfsmount` (`gdirect`), which rejects NFSv3 `CREATE(EXCLUSIVE)` (`O_EXCL`)
    /// and fixed-mode chmod/xattr operations — causing `FileManager.copyItem` to abort mid-flight and
    /// leave behind 0-byte files plus `._*` AppleDouble clutter.
    static func writeStream(from source: URL, to destination: URL, removeOnFailure: Bool) throws {
        let sourceFD = source.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY)
        }
        guard sourceFD >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = Darwin.close(sourceFD) }

        var sourceStat = stat()
        guard Darwin.fstat(sourceFD, &sourceStat) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let expectedBytes = Int64(sourceStat.st_size)

        let destFD = destination.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        }
        guard destFD >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var writtenTotal: Int64 = 0
        var writeFailed: Error?
        let bufferSize = 262_144
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        copyLoop: while true {
            let bytesRead = Darwin.read(sourceFD, buffer, bufferSize)
            if bytesRead == 0 {
                break copyLoop
            }
            if bytesRead < 0 {
                if errno == EINTR { continue }
                writeFailed = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                break copyLoop
            }
            var offset = 0
            while offset < bytesRead {
                let bytesWritten = Darwin.write(destFD, buffer.advanced(by: offset), bytesRead - offset)
                if bytesWritten < 0 {
                    if errno == EINTR { continue }
                    writeFailed = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    break copyLoop
                }
                if bytesWritten == 0 {
                    writeFailed = POSIXError(.EIO)
                    break copyLoop
                }
                offset += bytesWritten
                writtenTotal += Int64(bytesWritten)
            }
        }

        let closeResult = Darwin.close(destFD)
        if writeFailed == nil && closeResult != 0 {
            writeFailed = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if writeFailed == nil && writtenTotal != expectedBytes {
            writeFailed = DriveTransportError.invalidResponse(
                "文件写入不完整（预期 \(expectedBytes) 字节，实际 \(writtenTotal) 字节）。"
            )
        }
        if let error = writeFailed {
            if removeOnFailure {
                try? FileManager.default.removeItem(at: destination)
            }
            throw error
        }
    }

    /// Writes raw bytes using plain POSIX `open(O_WRONLY | O_CREAT | O_TRUNC)` without `O_EXCL`.
    static func writeRawBytes(_ data: Data, to destination: URL, removeOnFailure: Bool) throws {
        let destFD = destination.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        }
        guard destFD >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var writeFailed: Error?
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, !raw.isEmpty else { return }
            var offset = 0
            while offset < raw.count {
                let bytesWritten = Darwin.write(destFD, base.advanced(by: offset), raw.count - offset)
                if bytesWritten < 0 {
                    if errno == EINTR { continue }
                    writeFailed = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    return
                }
                if bytesWritten == 0 {
                    writeFailed = POSIXError(.EIO)
                    return
                }
                offset += bytesWritten
            }
        }

        let closeResult = Darwin.close(destFD)
        if writeFailed == nil && closeResult != 0 {
            writeFailed = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if let error = writeFailed {
            if removeOnFailure {
                try? FileManager.default.removeItem(at: destination)
            }
            throw error
        }
    }

    static func isReplacementArtifact(_ name: String) -> Bool {
        // iCloud may expose a hidden file as an evicted placeholder with another leading dot.
        guard name.hasPrefix(".") else { return false }
        let name = name.drop(while: { $0 == "." })
        return ["charkle-write-", "charkle-backup-", "charkle-icloud-", "charkle-replace-"].contains { name.hasPrefix($0) }
    }

    static func writeFile(_ source: URL, to destination: URL, beforeInstall: () throws -> Void = {}) throws {
        let fm = FileManager.default
        let directory = destination.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appending(path: ".charkle-write-" + UUID().uuidString)
        try writeStream(from: source, to: temporary, removeOnFailure: true)
        do {
            try beforeInstall()
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
        try installStagedFile(temporary, at: destination, removeStaging: true)
    }

    static func installStagedFile(
        _ staged: URL,
        at destination: URL,
        removeStaging: Bool = false,
        replace: (URL, URL, String) throws -> Void = replaceFile,
        move: (URL, URL) throws -> Void = renameFile
    ) throws {
        let fm = FileManager.default
        let backupName = ".charkle-backup-" + UUID().uuidString
        let backup = destination.deletingLastPathComponent().appending(path: backupName)
        var canRemoveStaging = removeStaging
        defer { if canRemoveStaging { try? fm.removeItem(at: staged) } }

        guard fm.fileExists(atPath: destination.path) else {
            try move(staged, destination)
            return
        }
        do {
            try replace(destination, staged, backupName)
        } catch let replacementError {
            let reportedOriginal = (replacementError as NSError).userInfo["NSFileOriginalItemLocationKey"] as? URL
            let original = reportedOriginal ?? (fm.fileExists(atPath: backup.path) ? backup : destination)
            if original.standardizedFileURL != destination.standardizedFileURL {
                do {
                    try move(original, destination)
                } catch {
                    if original.standardizedFileURL == staged.standardizedFileURL {
                        canRemoveStaging = false
                    }
                    Self.logger.error("File replacement recovery failed: \(String(describing: error), privacy: .private)")
                    throw CocoaError(.fileWriteUnknown, userInfo: [
                        NSLocalizedDescriptionKey: "文件替换失败，旧文件未能恢复到原位置。",
                        NSUnderlyingErrorKey: error,
                        "NSFileOriginalItemLocationKey": original
                    ])
                }
            } else if !fm.fileExists(atPath: destination.path) {
                // Foundation could have taken ownership of the staging file before reporting the failure.
                canRemoveStaging = false
                throw replacementError
            }
            guard fm.fileExists(atPath: staged.path) else { throw replacementError }
            try move(staged, destination)
        }
        try? fm.removeItem(at: backup)
    }

    private static let logger = Logger(subsystem: "com.charkle.core", category: "FileReplacement")

    private static func replaceFile(_ destination: URL, _ staged: URL, backupName: String) throws {
        do {
            try renameFile(staged, destination)
        } catch let error as POSIXError where [.ENOTSUP, .ENOSYS, .EINVAL].contains(error.code) {
            _ = try FileManager.default.replaceItemAt(
                destination, withItemAt: staged, backupItemName: backupName,
                options: [.usingNewMetadataOnly, .withoutDeletingBackupItem]
            )
        }
    }

    static func renameFile(_ source: URL, _ destination: URL) throws {
        try source.withUnsafeFileSystemRepresentation { from in
            try destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { throw POSIXError(.EINVAL) }
                guard Darwin.rename(from, to) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
    }

    static func installDownloadedFile(_ source: URL, at destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            // A URLSession temporary file can live on a different volume.
            try writeFile(source, to: destination)
        } else {
            try FileManager.default.moveItem(at: source, to: destination)
        }
    }
}
