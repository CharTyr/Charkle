import Foundation

public enum LocalImportMode: String, Codable, CaseIterable, Sendable {
    case ask, copy, move, link

    public static var allCases: [LocalImportMode] {
        #if os(macOS)
        [.ask, .copy, .move, .link]
        #else
        [.ask, .copy, .move]
        #endif
    }

    public var localizedTitle: String {
        switch self {
        case .ask: "每次询问"
        case .copy: "复制"
        case .move: "移动"
        case .link: "连接"
        }
    }
}

public struct LocalImportMoveReport: Sendable, Equatable {
    public fileprivate(set) var moved = 0
    public fileprivate(set) var unverified = 0
    public fileprivate(set) var failed = 0

    public init(moved: Int = 0, unverified: Int = 0, failed: Int = 0) {
        self.moved = moved
        self.unverified = unverified
        self.failed = failed
    }
}

public enum LocalImportTransfer {
    public static func linkableSources(
        in inputs: [CaptureInput], protectedRoots: [URL]
    ) -> [URL] {
        let rootPaths = protectedRoots.map(comparisonPath)
        var seen = Set<String>()
        return inputs.compactMap { input in
            let url: URL
            switch input {
            case .fileURL(let candidate), .linkedFileURL(let candidate):
                url = candidate
            default:
                return nil
            }
            guard url.isFileURL else { return nil }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            let path = comparisonPath(resolved)
            guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey]),
                  values.isRegularFile == true || (values.isDirectory == true && values.isPackage == false),
                  !rootPaths.contains(where: {
                      path.hasPrefix($0) || (values.isDirectory == true && $0.hasPrefix(path))
                  }),
                  !isSpecialImport(resolved),
                  seen.insert(path).inserted else { return nil }
            return url
        }
    }

    public static func applyingImportMode(
        _ mode: LocalImportMode, to inputs: [CaptureInput], protectedRoots: [URL]
    ) -> [CaptureInput] {
        guard mode == .link else { return inputs }
        let eligible = Set(linkableSources(in: inputs, protectedRoots: protectedRoots).map(comparisonPath))
        guard !eligible.isEmpty else { return inputs }
        return inputs.map { input in
            switch input {
            case .fileURL(let url) where url.isFileURL && eligible.contains(comparisonPath(url)):
                return .linkedFileURL(url)
            default:
                return input
            }
        }
    }

    public static func movableSources(
        in inputs: [CaptureInput], protectedRoots: [URL], fileManager: FileManager = .default
    ) -> [URL] {
        let rootPaths = protectedRoots.map(comparisonPath)
        var seen = Set<String>()
        return inputs.compactMap { input in
            guard case .fileURL(let url) = input, url.isFileURL else { return nil }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            let path = comparisonPath(resolved)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink == false,
                  values.isRegularFile == true || (values.isDirectory == true && values.isPackage == false),
                  !rootPaths.contains(where: {
                      path.hasPrefix($0) || (values.isDirectory == true && $0.hasPrefix(path))
                  }),
                  !isSpecialImport(resolved),
                  fileManager.isDeletableFile(atPath: url.path),
                  seen.insert(path).inserted else { return nil }
            return url
        }
    }

    @concurrent
    public static func trashVerifiedSources(
        _ sources: [URL], importedHashes: Set<String>,
        trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) async -> LocalImportMoveReport {
        var report = LocalImportMoveReport()
        let fileManager = FileManager.default

        func move(_ url: URL) {
            do {
                try trash(url)
                report.moved += 1
            } catch {
                report.failed += 1
            }
        }

        for source in sources {
            let accessed = source.startAccessingSecurityScopedResource()
            defer { if accessed { source.stopAccessingSecurityScopedResource() } }
            guard let original = FileSnapshot(source), !isSpecialImport(source) else {
                report.unverified += 1
                continue
            }
            if original.type == .typeDirectory,
               (try? source.resourceValues(forKeys: [.isPackageKey]).isPackage) == false {
                let contents = scanDirectory(source, fileManager: fileManager)
                let verified = contents.files.filter { url, snapshot in
                    matchesImport(url, snapshot: snapshot, importedHashes: importedHashes)
                }
                report.unverified += contents.unverified + contents.files.count - verified.count
                if contents.unverified == 0, verified.count == contents.files.count, !verified.isEmpty {
                    let current = scanDirectory(source, fileManager: fileManager)
                    if current.unverified == 0, current.files == contents.files, FileSnapshot(source) == original {
                        move(source)
                        continue
                    }
                    report.unverified += 1
                } else if contents.unverified == 0, contents.files.isEmpty {
                    report.unverified += 1
                }
                for (url, snapshot) in verified {
                    if FileSnapshot(url) == snapshot {
                        move(url)
                    } else {
                        report.unverified += 1
                    }
                }
            } else if matchesImport(source, snapshot: original, importedHashes: importedHashes) {
                move(source)
            } else {
                report.unverified += 1
            }
        }
        return report
    }

    public static func sha256Hex(of url: URL) throws -> String {
        try MediaPipeline.digests(url).sha256
    }

    private static func comparisonPath(_ url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let path = resolved.path.precomposedStringWithCanonicalMapping
        let comparison = (try? resolved.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames) == true ? path : path.lowercased()
        return comparison.hasSuffix("/") ? comparison : comparison + "/"
    }

    private static func isSpecialImport(_ url: URL) -> Bool {
        PureRefCodec.isPureRefFileURL(url) || EaglePackImporter.isRecognizedMaterialPackage(url)
    }

    private struct FileSnapshot: Equatable {
        let type: FileAttributeType
        let fileNumber: UInt64
        let volumeNumber: UInt64
        let size: UInt64
        let modified: Date

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let type = attributes[.type] as? FileAttributeType,
                  let fileNumber = attributes[.systemFileNumber] as? UInt64,
                  let volumeNumber = attributes[.systemNumber] as? UInt64,
                  let size = attributes[.size] as? UInt64,
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            self.type = type
            self.fileNumber = fileNumber
            self.volumeNumber = volumeNumber
            self.size = size
            self.modified = modified
        }
    }

    private static func matchesImport(_ url: URL, snapshot: FileSnapshot, importedHashes: Set<String>) -> Bool {
        guard snapshot.type == .typeRegular, FileSnapshot(url) == snapshot,
              let hash = try? sha256Hex(of: url), importedHashes.contains(hash) else { return false }
        return FileSnapshot(url) == snapshot
    }

    private static func scanDirectory(
        _ directory: URL, fileManager: FileManager, depth: Int = 0
    ) -> (files: [URL: FileSnapshot], unverified: Int) {
        let keys: Set<URLResourceKey> = [.isPackageKey, .isHiddenKey]
        guard depth < 16, let children = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)
        ) else { return ([:], 1) }

        var files: [URL: FileSnapshot] = [:]
        var unverified = 0
        for child in children {
            guard let snapshot = FileSnapshot(child) else {
                unverified += 1
                continue
            }
            let name = child.lastPathComponent
            if snapshot.type == .typeRegular,
               name == ".DS_Store" || name.hasPrefix("._") || name == "Icon\r" || name == ".localized" {
                continue
            }
            guard let values = try? child.resourceValues(forKeys: keys), values.isHidden == false,
                  !name.hasPrefix("."), !LiveCharkleEngine.skippedDirectoryNames.contains(name),
                  !isSpecialImport(child) else {
                unverified += 1
                continue
            }
            if snapshot.type == .typeRegular {
                files[child] = snapshot
            } else if snapshot.type == .typeDirectory, values.isPackage == false {
                let nested = scanDirectory(child, fileManager: fileManager, depth: depth + 1)
                files.merge(nested.files) { current, _ in current }
                unverified += nested.unverified
            } else {
                unverified += 1
            }
        }
        return (files, unverified)
    }
}
