#if canImport(AppKit)
import AppKit
#endif
import AVFoundation
import CoreGraphics
import CoreText
import CryptoKit
import Darwin
import Foundation
import ImageIO
import ModelIO
import PDFKit
import QuickLookThumbnailing
import SceneKit
import SceneKit.ModelIO
import Synchronization
import UniformTypeIdentifiers

private nonisolated final class OriginalDirectoryIndex: Sendable {
    private struct Entry {
        var directory: String?
        var legacyFile: String?
    }

    private struct State {
        var modSec: Int = -1
        var modNsec: Int = -1
        var ctimeSec: Int = -1
        var ctimeNsec: Int = -1
        var dirSize: Int64 = -1
        var byStem: [String: Entry] = [:]
        var valid: Bool = false
    }

    private let state = Mutex(State())

    func invalidate() {
        state.withLock { $0.valid = false }
    }

    func lookup(stem: String, in directory: URL, legacyOnly: Bool = false) -> URL? {
        var dirStat = stat()
        let statOK = directory.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return stat(path, &dirStat) == 0
        }
        guard statOK else { return nil }

        let modSec = dirStat.st_mtimespec.tv_sec
        let modNsec = dirStat.st_mtimespec.tv_nsec
        let ctimeSec = dirStat.st_ctimespec.tv_sec
        let ctimeNsec = dirStat.st_ctimespec.tv_nsec
        let dirSize = dirStat.st_size

        func matchingName(_ entry: Entry?) -> String? {
            legacyOnly ? entry?.legacyFile : (entry?.directory ?? entry?.legacyFile)
        }

        let cachedName: String?? = state.withLock { st in
            guard st.valid,
                  st.modSec == modSec,
                  st.modNsec == modNsec,
                  st.ctimeSec == ctimeSec,
                  st.ctimeNsec == ctimeNsec,
                  st.dirSize == dirSize else {
                return nil
            }
            return .some(matchingName(st.byStem[stem]))
        }

        if let resolved = cachedName {
            guard let fileName = resolved else { return nil }
            let candidate = directory.appending(path: fileName)
            return MediaPipeline.fileExistsFast(candidate) ? candidate : nil
        }

        let scanned = Self.scanDirectory(directory)
        state.withLock { st in
            st.modSec = modSec
            st.modNsec = modNsec
            st.ctimeSec = ctimeSec
            st.ctimeNsec = ctimeNsec
            st.dirSize = dirSize
            st.byStem = scanned
            st.valid = true
        }
        guard let fileName = matchingName(scanned[stem]) else { return nil }
        let candidate = directory.appending(path: fileName)
        return MediaPipeline.fileExistsFast(candidate) ? candidate : nil
    }

    private static func scanDirectory(_ directory: URL) -> [String: Entry] {
        var map: [String: Entry] = [:]
        directory.withUnsafeFileSystemRepresentation { path in
            guard let path, let dir = opendir(path) else { return }
            defer { closedir(dir) }
            while let entryPtr = readdir(dir) {
                let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { cStr in
                        String(cString: cStr)
                    }
                }
                guard !name.hasPrefix(".") else { continue }
                let type = Int32(entryPtr.pointee.d_type)
                if type == DT_DIR ||
                    (type == DT_UNKNOWN && MediaPipeline.isDirectory(directory.appending(path: name))) {
                    map[name, default: Entry()].directory = name
                } else if type == DT_REG ||
                            (type == DT_UNKNOWN && MediaPipeline.isRegularFile(directory.appending(path: name))) {
                    let stem = name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name
                    if map[stem]?.legacyFile == nil {
                        map[stem, default: Entry()].legacyFile = name
                    }
                }
            }
        }
        return map
    }
}

/// Bounded thread-safe cache of asset IDs verified to have opaque originals,
/// preventing repeated disk decodes during lazy alpha-PNG sidecar probing.
private nonisolated final class CheckedOpaqueAlphaCache: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<UUID> = []

    func contains(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ids.contains(id)
    }

    func insert(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if ids.count >= 32_768 {
            ids.removeAll(keepingCapacity: true)
        }
        ids.insert(id)
    }

    func remove(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        ids.remove(id)
    }
}

nonisolated final class RecentInternalWrites: Sendable {
    private let timestamps = Mutex<[UUID: ContinuousClock.Instant]>([:])

    func stamp(_ id: UUID) {
        timestamps.withLock { $0[id] = .now }
    }

    func contains(_ id: UUID, within interval: TimeInterval) -> Bool {
        guard interval >= 0 else { return false }
        return timestamps.withLock { timestamps in
            guard let timestamp = timestamps[id] else { return false }
            if interval.isInfinite { return true }
            let elapsed = timestamp.duration(to: .now).components
            return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18 <= interval
        }
    }
}

private nonisolated struct LinkedOriginalDescriptor: Codable, Sendable {
    var path: String
    var bookmarkData: Data?
}

private nonisolated final class LinkedOriginalResolutionCache: Sendable {
    private struct Entry {
        let url: URL?
        let expiresAt: ContinuousClock.Instant
    }

    private let entries = Mutex<[UUID: Entry]>([:])

    func lookup(_ id: UUID) -> URL?? {
        let now = ContinuousClock.now
        return entries.withLock { map in
            guard let entry = map[id] else { return nil }
            guard entry.expiresAt > now else {
                map.removeValue(forKey: id)
                return nil
            }
            return .some(entry.url)
        }
    }

    func store(_ url: URL?, for id: UUID, ttl: Duration = .seconds(2)) {
        let expires = ContinuousClock.now + ttl
        entries.withLock { map in
            if map.count >= 4_096 {
                map.removeAll(keepingCapacity: true)
            }
            map[id] = Entry(url: url, expiresAt: expires)
        }
    }

    func remove(_ id: UUID) {
        entries.withLock { _ = $0.removeValue(forKey: id) }
    }
}

private nonisolated final class DirectoryBytesCache: Sendable {
    private struct Stamp: Equatable {
        let modSec: Int
        let modNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
        let size: Int64
    }

    private struct State {
        var thumbsStamp: Stamp?
        var previewsStamp: Stamp?
        var totalBytes: Int64 = 0
        var valid: Bool = false
    }

    private let state = Mutex(State())

    func invalidate() {
        state.withLock { $0.valid = false }
    }

    func totalBytes(thumbnails: URL, previews: URL) -> Int64 {
        let tStamp = Self.directoryStamp(thumbnails)
        let pStamp = Self.directoryStamp(previews)
        if let cached = state.withLock({ st -> Int64? in
            guard st.valid, st.thumbsStamp == tStamp, st.previewsStamp == pStamp else { return nil }
            return st.totalBytes
        }) {
            return cached
        }
        let total = Self.sumRegularFileBytes(in: thumbnails) + Self.sumRegularFileBytes(in: previews)
        state.withLock { st in
            st.thumbsStamp = tStamp
            st.previewsStamp = pStamp
            st.totalBytes = total
            st.valid = true
        }
        return total
    }

    private static func directoryStamp(_ url: URL) -> Stamp? {
        var st = stat()
        let ok = url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return stat(path, &st) == 0
        }
        guard ok else { return nil }
        return Stamp(
            modSec: st.st_mtimespec.tv_sec,
            modNsec: st.st_mtimespec.tv_nsec,
            ctimeSec: st.st_ctimespec.tv_sec,
            ctimeNsec: st.st_ctimespec.tv_nsec,
            size: st.st_size
        )
    }

    private static func sumRegularFileBytes(in directory: URL) -> Int64 {
        var total: Int64 = 0
        directory.withUnsafeFileSystemRepresentation { dirPath in
            guard let dirPath, let dir = opendir(dirPath) else { return }
            defer { closedir(dir) }
            let dirFD = dirfd(dir)
            while let entryPtr = readdir(dir) {
                let dType = Int32(entryPtr.pointee.d_type)
                if dType == DT_DIR { continue }
                var st = stat()
                let statOK = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr -> Bool in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { cStr in
                        if cStr[0] == 46 { return false } // skip '.' prefixed entries
                        return fstatat(dirFD, cStr, &st, AT_SYMLINK_NOFOLLOW) == 0
                    }
                }
                if statOK, (st.st_mode & S_IFMT) == S_IFREG {
                    total += st.st_size
                }
            }
        }
        return total
    }
}

public nonisolated struct MediaPipeline: Sendable {
    public let directory: URL
    let originals: URL
    let linkedOriginals: URL
    let staging: URL
    private let thumbnails: URL
    private let previews: URL
    private let clipThumbnails: URL
    private let originalIndex = OriginalDirectoryIndex()
    private let linkedResolutionCache = LinkedOriginalResolutionCache()
    private let checkedOpaqueAlpha = CheckedOpaqueAlphaCache()
    private let thumbnailBytesCache = DirectoryBytesCache()
    private let originalMutations = NSLock()
    let recentInternalWrites = RecentInternalWrites()

    public init(directory: URL) throws {
        self.directory = directory
        originals = directory.appending(path: "Originals", directoryHint: .isDirectory)
        linkedOriginals = directory.appending(path: "LinkedOriginals", directoryHint: .isDirectory)
        thumbnails = directory.appending(path: "Thumbnails", directoryHint: .isDirectory)
        previews = directory.appending(path: "Previews", directoryHint: .isDirectory)
        clipThumbnails = directory.appending(path: "ClipThumbnails", directoryHint: .isDirectory)
        staging = directory.appending(path: "Staging", directoryHint: .isDirectory)
        for location in [originals, linkedOriginals, thumbnails, previews, clipThumbnails, staging] {
            try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        }
        _ = EphemeralCookieFile.sweepStaleFiles(in: staging)
    }

    public static let richLayoutDocumentExtensions: Set<String> = [
        "docx", "doc", "docm", "wps",
        "xlsx", "xls", "xlsm", "xlsb", "et", "ods",
        "pptx", "ppt", "pptm", "pps", "ppsx", "dps", "odp",
        "rtf", "pages", "numbers", "key",
        "odt", "epub", "ofd"
    ]

    public static func isRichLayoutDocumentExtension(_ ext: String) -> Bool {
        richLayoutDocumentExtensions.contains(ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func fileExistsFast(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return access(path, F_OK) == 0
        }
    }

    func invalidateOriginalIndex() {
        originalIndex.invalidate()
        thumbnailBytesCache.invalidate()
    }

    public static func mayHaveAlphaExtension(fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "svg", "webp", "gif", "apng", "ico", "tif", "tiff":
            return true
        default:
            return false
        }
    }

    public func thumbnailURL(for id: UUID, tier: ThumbnailTier) -> URL? {
        let url = thumbnailPath(id, tier: tier)
        return Self.fileExistsFast(url) ? url : nil
    }

    public func alphaThumbnailURL(for id: UUID, tier: ThumbnailTier) -> URL? {
        let url = alphaThumbnailPath(id, tier: tier)
        return Self.fileExistsFast(url) ? url : nil
    }

    /// Checks the indexed local original only for assets that still need an alpha probe.
    public func hasPotentiallyUncheckedAlphaOriginal(for id: UUID) -> Bool {
        guard !checkedOpaqueAlpha.contains(id),
              alphaThumbnailURL(for: id, tier: .grid520) == nil,
              let orig = originalFile(forID: id) ?? resolveLinkedDescriptor(for: id) else {
            return false
        }
        return Self.mayHaveAlphaExtension(fileName: orig.lastPathComponent)
    }

    /// Preferred local display thumbnail URL: alpha-preserving `.png` sidecar when available,
    /// falling back to the cross-platform wire `.jpg` thumbnail.
    public func displayThumbnailURL(for id: UUID, tier: ThumbnailTier) -> URL? {
        if let alpha = alphaThumbnailURL(for: id, tier: tier) {
            return alpha
        }
        return thumbnailURL(for: id, tier: tier)
    }

    func thumbnailPath(_ id: UUID, tier: ThumbnailTier = .grid520) -> URL {
        (tier == .grid520 ? thumbnails : previews).appending(path: id.uuidString + ".jpg")
    }

    func alphaThumbnailPath(_ id: UUID, tier: ThumbnailTier = .grid520) -> URL {
        (tier == .grid520 ? thumbnails : previews).appending(path: id.uuidString + ".png")
    }

    /// Lazily generates alpha-preserving `.png` sidecar thumbnails for an already-imported local
    /// asset when its original carries real transparency, recovering dark-mode alpha without re-import.
    public func ensureAlphaThumbnail(for asset: AssetRecord, tier: ThumbnailTier) -> URL? {
        if let existing = alphaThumbnailURL(for: asset.id, tier: tier) {
            return existing
        }
        guard asset.mediaKind == .image || asset.mediaKind == .animatedImage || asset.mediaKind == .designFile,
              Self.mayHaveAlphaExtension(fileName: asset.fileName),
              !checkedOpaqueAlpha.contains(asset.id),
              let original = cachedOriginal(for: asset) else {
            return nil
        }
        let maxLazyBytes: Int64 = 20 * 1_024 * 1_024
        guard Self.bytes(original) <= maxLazyBytes else {
            checkedOpaqueAlpha.insert(asset.id)
            return nil
        }
        let ext = (asset.fileName as NSString).pathExtension.lowercased()
        let decoded: CGImage? = autoreleasepool {
            if let raster = Self.raster(original)?.poster {
                return raster
            }
            if ext == "svg" {
                return SVGPreview.render(original)
            }
            return nil
        }
        guard let image = decoded, MediaArtwork.hasTransparency(image) else {
            checkedOpaqueAlpha.insert(asset.id)
            return nil
        }
        try? writeAlphaSidecars(for: image, assetID: asset.id)
        if let ready = alphaThumbnailURL(for: asset.id, tier: tier) {
            return ready
        }
        return tier == .grid520 ? nil : alphaThumbnailURL(for: asset.id, tier: .grid520)
    }

    private func writeAlphaSidecars(for image: CGImage, assetID: UUID) throws {
        defer { thumbnailBytesCache.invalidate() }
        checkedOpaqueAlpha.remove(assetID)
        try autoreleasepool {
            if let alphaGrid = MediaArtwork.resize(image, maxSide: 520, preserveAlpha: true),
               MediaArtwork.hasTransparency(alphaGrid),
               let pngData = MediaArtwork.encode(alphaGrid, type: .png) {
                try pngData.write(to: alphaThumbnailPath(assetID, tier: .grid520), options: .atomic)
            } else {
                try removeIfPresent(alphaThumbnailPath(assetID, tier: .grid520))
            }

            let previewAlphaPath = alphaThumbnailPath(assetID, tier: .preview1400)
            if max(image.width, image.height) > 520 {
                let alphaPreview = max(image.width, image.height) <= 1_400
                    ? image
                    : MediaArtwork.resize(image, maxSide: 1_400, preserveAlpha: true)
                if let alphaPreview,
                   MediaArtwork.hasTransparency(alphaPreview),
                   let previewPNG = MediaArtwork.encode(alphaPreview, type: .png) {
                    try previewPNG.write(to: previewAlphaPath, options: .atomic)
                } else {
                    try removeIfPresent(previewAlphaPath)
                }
            } else {
                try removeIfPresent(previewAlphaPath)
            }
        }
    }

    private func removeAlphaSidecars(for assetID: UUID) throws {
        defer { thumbnailBytesCache.invalidate() }
        try removeIfPresent(alphaThumbnailPath(assetID, tier: .grid520))
        try removeIfPresent(alphaThumbnailPath(assetID, tier: .preview1400))
    }

    func clipThumbnailDirectory(for assetID: UUID) -> URL {
        clipThumbnails.appending(path: assetID.uuidString, directoryHint: .isDirectory)
    }

    func clipThumbnailPath(assetID: UUID, clipID: UUID) -> URL {
        clipThumbnailDirectory(for: assetID).appending(path: clipID.uuidString + ".jpg")
    }

    public func clipThumbnailURL(assetID: UUID, clipID: UUID) -> URL? {
        let url = clipThumbnailPath(assetID: assetID, clipID: clipID)
        return Self.fileExistsFast(url) ? url : nil
    }

    @discardableResult
    func writeClipThumbnail(assetID: UUID, clipID: UUID, imageData: Data) throws -> URL {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LibraryDatabaseError("无法解析片段关键帧缩略图数据。")
        }
        let resized = MediaArtwork.resize(cgImage, maxSide: 480) ?? cgImage
        guard let jpeg = MediaArtwork.encode(resized, type: .jpeg) else {
            throw LibraryDatabaseError("无法编码片段关键帧 JPEG 缩略图。")
        }
        let dir = clipThumbnailDirectory(for: assetID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = clipThumbnailPath(assetID: assetID, clipID: clipID)
        try jpeg.write(to: dest, options: .atomic)
        return dest
    }

    func removeClipThumbnail(assetID: UUID, clipID: UUID) throws {
        try removeIfPresent(clipThumbnailPath(assetID: assetID, clipID: clipID))
        let dir = clipThumbnailDirectory(for: assetID)
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: dir.path), contents.isEmpty {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func removeAllClipThumbnails(for assetID: UUID) throws {
        try removeIfPresent(clipThumbnailDirectory(for: assetID))
    }

    /// Reverts a `webBookmark` asset that currently has an in-place downloaded video original back into
    /// a lightweight online bookmark stub (`.md` for social/video posts, `.url` for generic pages),
    /// freeing the local video file while preserving cover artwork, tags, notes, rating, and clip annotations.
    @discardableResult
    func revertBookmarkVideoOriginalToStub(
        for asset: AssetRecord, save: (AssetRecord) throws -> Void
    ) throws -> Int64 {
        guard asset.mediaKind == .webBookmark, asset.hasAttachedVideoFile else {
            throw LibraryDatabaseError("仅支持释放已合并到网页/视频书签的本地视频缓存。")
        }
        let oldVideoURL = cachedOriginal(for: asset)
        let oldBytes: Int64 = {
            if let oldVideoURL,
               let vals = try? oldVideoURL.resourceValues(forKeys: [.fileSizeKey]),
               let sz = vals.fileSize {
                return Int64(sz)
            }
            return max(Int64(0), asset.fileSizeBytes)
        }()

        let rawStem = asset.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ((asset.fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines))
            : asset.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanStem = Self.sanitizedStubStem(rawStem.isEmpty ? "Bookmark" : rawStem)

        let stubExt: String
        let stubMIME: String
        let stubData: Data
        if let post = asset.richMetadata?.socialPost {
            let resolved = ResolvedSocialPost(
                metadata: post,
                primaryMediaDownloadURL: nil,
                primaryMediaKind: nil,
                primaryThumbnailURL: nil,
                extractedTags: []
            )
            stubExt = "md"
            stubMIME = "text/markdown"
            stubData = Data(resolved.markdownDocument.utf8)
        } else {
            let rawSource = asset.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawCanonical = asset.richMetadata?.webPage?.canonicalURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetURL: String = {
                if let rawSource, !rawSource.isEmpty { return rawSource }
                if let rawCanonical, !rawCanonical.isEmpty { return rawCanonical }
                return "https://charkle.app"
            }()
            stubExt = "url"
            stubMIME = "text/uri-list"
            stubData = Data("[InternetShortcut]\r\nURL=\(targetURL)\r\n".utf8)
        }

        let stagedStub = staging.appending(path: "release-stub-\(UUID().uuidString).\(stubExt)")
        try stubData.write(to: stagedStub, options: .atomic)
        defer { try? FileManager.default.removeItem(at: stagedStub) }
        let digest = try Self.digests(stagedStub)

        var stub = asset
        stub.fileName = "\(cleanStem).\(stubExt)"
        stub.mimeType = stubMIME
        stub.contentHash = digest.sha256
        stub.fileSizeBytes = digest.bytes
        stub.isLocalOriginalCached = true
        stub.pinnedOffline = false
        stub.richMetadata?.videoMetadata = nil
        try save(stub)
        _ = try installOriginal(stagedStub, for: stub, moveSource: true)

        return max(Int64(0), oldBytes - digest.bytes)
    }

    private static func sanitizedStubStem(_ raw: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\?*\"<>|\n\r\t")
        let cleaned = raw.components(separatedBy: illegal).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        let bounded = String(cleaned.prefix(96)).trimmingCharacters(in: .whitespacesAndNewlines)
        return bounded.isEmpty ? "Bookmark" : bounded
    }

    private static let unsafeFileNameCharacters = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)

    static func storageNameParts(_ name: String) -> (stem: String, extensionSuffix: String) {
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let ext = name[name.index(after: dot)...]
            if !ext.isEmpty, ext.utf8.count <= 16, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                return (String(name[..<dot]), "." + ext)
            }
        }
        return (name, "")
    }

    static func storageFileName(for fileName: String) -> String {
        let cleaned = fileName.components(separatedBy: unsafeFileNameCharacters).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = storageNameParts(cleaned)
        let suffix = parts.extensionSuffix
        let stem = String(parts.stem.drop(while: { $0 == "." || $0.isWhitespace }))
        var remaining = 255 - suffix.utf8.count
        if !stem.isEmpty, stem.utf8.count <= remaining { return stem + suffix }
        let bounded = stem.prefix { character in
            remaining -= String(character).utf8.count
            return remaining >= 0
        }
        return (bounded.isEmpty ? "Original" : String(bounded)) + suffix
    }

    static func isOriginalCandidate(name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("."), !name.hasPrefix("~$"), !name.hasSuffix("~") else {
            return false
        }
        let lowercased = name.lowercased()
        return !lowercased.hasSuffix(".tmp") && !lowercased.hasSuffix(".swp")
            && name.firstMatch(of: /\.sb-[0-9a-fA-F]{8}-[a-zA-Z0-9]{6}$/) == nil
    }

    package static func originalEditAssetID(forPath path: String, in originalsPath: String) -> UUID? {
        let prefix = originalsPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, isOriginalCandidate(name: String(parts[1])) else { return nil }
        return UUID(uuidString: String(parts[0]))
    }

    private static func fileType(_ url: URL) -> mode_t? {
        url.withUnsafeFileSystemRepresentation { path in
            var info = stat()
            guard let path, lstat(path, &info) == 0 else { return nil }
            return info.st_mode & S_IFMT
        }
    }

    fileprivate static func isDirectory(_ url: URL) -> Bool {
        fileType(url) == S_IFDIR
    }

    fileprivate static func isRegularFile(_ url: URL) -> Bool {
        fileType(url) == S_IFREG
    }

    func originalDirectory(for id: UUID) -> URL {
        originals.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    func originalPath(for asset: AssetRecord) -> URL {
        originalDirectory(for: asset.id).appending(path: Self.storageFileName(for: asset.fileName))
    }

    private func legacyOriginalPath(for id: UUID, fileName: String) -> URL {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let safe = ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let name = id.uuidString + (safe.isEmpty ? "" : "." + safe.prefix(16))
        return originals.appending(path: name)
    }

    private func indexedLegacyOriginal(for id: UUID) -> URL? {
        guard let url = originalIndex.lookup(stem: id.uuidString, in: originals, legacyOnly: true),
              Self.isRegularFile(url) else { return nil }
        return url
    }

    private func originalFile(forID id: UUID) -> URL? {
        guard let url = originalIndex.lookup(stem: id.uuidString, in: originals) else { return nil }
        if Self.isDirectory(url) {
            return Self.resolveOriginal(from: Self.originalFiles(in: url)) ?? indexedLegacyOriginal(for: id)
        }
        return Self.isRegularFile(url) ? url : nil
    }

    private static func regularFiles(in directory: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return files.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    private static func preservedSiblingList(in directory: URL) -> URL {
        directory.appending(path: ".charkle-preserved-siblings")
    }

    /// Keep files left by Save As out of original resolution after the actual original is evicted.
    /// A present but unreadable list leaves these files untouched.
    private static func preservedSiblingNames(in directory: URL) -> Set<String>? {
        let list = preservedSiblingList(in: directory)
        guard fileExistsFast(list) else { return [] }
        guard let data = try? Data(contentsOf: list) else { return nil }
        return try? JSONDecoder().decode(Set<String>.self, from: data)
    }

    private static func originalFiles(in directory: URL) -> [URL] {
        guard let preserved = preservedSiblingNames(in: directory) else { return [] }
        return regularFiles(in: directory).filter { !preserved.contains($0.lastPathComponent.lowercased()) }
    }

    private static func isUnpreservedOriginal(_ url: URL) -> Bool {
        guard isRegularFile(url), isDirectory(url.deletingLastPathComponent()),
              let preserved = preservedSiblingNames(in: url.deletingLastPathComponent()) else { return false }
        return !preserved.contains(url.lastPathComponent.lowercased())
    }

    private static func resolveOriginal(from files: [URL], expectedName: String? = nil) -> URL? {
        if let expectedName, let exact = files.first(where: { $0.lastPathComponent == expectedName }) {
            return exact
        }
        let candidates = files.filter { isOriginalCandidate(name: $0.lastPathComponent) }
        if candidates.count <= 1 { return candidates.first }
        return candidates.map { file in
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return (url: file, modified: modified)
        }.max { ($0.modified, $0.url.lastPathComponent) < ($1.modified, $1.url.lastPathComponent) }?.url
    }

    private func linkedDescriptorPath(for id: UUID) -> URL {
        linkedOriginals.appending(path: id.uuidString + ".json")
    }

    private static func isInsideSystemTrash(_ url: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents
        return components.contains(".Trash") || components.contains(".Trashes")
    }

    private static func isUsableLinkedFile(_ url: URL) -> Bool {
        guard !isInsideSystemTrash(url) else { return false }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard !isInsideSystemTrash(resolved) else { return false }
        return resolved.withUnsafeFileSystemRepresentation { path in
            var info = stat()
            guard let path, stat(path, &info) == 0 else { return false }
            return (info.st_mode & S_IFMT) == S_IFREG
        }
    }

    func saveLinkedOriginal(_ resolvedSource: URL, bookmarkTarget: URL, for id: UUID) throws {
        let bookmark = (try? resolvedSource.bookmarkData(
            options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil
        )) ?? (try? bookmarkTarget.bookmarkData(
            options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil
        ))
        let descriptor = LinkedOriginalDescriptor(path: resolvedSource.path, bookmarkData: bookmark)
        try originalMutations.withLock {
            linkedResolutionCache.remove(id)
            try JSONEncoder().encode(descriptor).write(to: linkedDescriptorPath(for: id), options: .atomic)
        }
    }

    private func resolveLinkedDescriptor(for id: UUID, refreshBookmark: Bool = true) -> URL? {
        if let cached = linkedResolutionCache.lookup(id) {
            guard let url = cached, Self.isUsableLinkedFile(url) else { return nil }
            return url
        }
        let descriptorURL = linkedDescriptorPath(for: id)
        guard Self.fileExistsFast(descriptorURL),
              let data = try? Data(contentsOf: descriptorURL),
              let descriptor = try? JSONDecoder().decode(LinkedOriginalDescriptor.self, from: data) else {
            linkedResolutionCache.store(nil, for: id)
            return nil
        }
        if !descriptor.path.isEmpty {
            let direct = URL(fileURLWithPath: descriptor.path)
            if Self.isUsableLinkedFile(direct) {
                let normalized = direct.resolvingSymlinksInPath().standardizedFileURL
                linkedResolutionCache.store(normalized, for: id)
                return normalized
            }
        }
        if let bookmarkData = descriptor.bookmarkData {
            var isStale = false
            if let resolvedRaw = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                let resolved = resolvedRaw.resolvingSymlinksInPath().standardizedFileURL
                if Self.isUsableLinkedFile(resolved) {
                    if resolved.path != descriptor.path || isStale {
                        guard refreshBookmark else { return resolved }
                        let refreshedBookmark = isStale
                            ? (try? resolved.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil))
                            : nil
                        let updated = LinkedOriginalDescriptor(
                            path: resolved.path,
                            bookmarkData: refreshedBookmark ?? bookmarkData
                        )
                        try? JSONEncoder().encode(updated).write(to: descriptorURL, options: .atomic)
                    }
                    linkedResolutionCache.store(resolved, for: id)
                    return resolved
                }
            }
        }
        linkedResolutionCache.store(nil, for: id)
        return nil
    }

    public func resolvedLinkedOriginal(for asset: AssetRecord) -> URL? {
        resolvedLinkedOriginal(for: asset, refreshBookmark: true)
    }

    private func resolvedLinkedOriginal(for asset: AssetRecord, refreshBookmark: Bool) -> URL? {
        if let rawPath = asset.linkedOriginalPath, !rawPath.isEmpty {
            let direct = URL(fileURLWithPath: rawPath)
            if Self.isUsableLinkedFile(direct) {
                return direct.resolvingSymlinksInPath().standardizedFileURL
            }
        }
        guard asset.isLinkedOriginal || Self.fileExistsFast(linkedDescriptorPath(for: asset.id)) else {
            return nil
        }
        return resolveLinkedDescriptor(for: asset.id, refreshBookmark: refreshBookmark)
    }

    public func storedOriginal(for asset: AssetRecord) -> URL? {
        let url = originalPath(for: asset)
        if Self.isUnpreservedOriginal(url) { return url }
        let legacy = legacyOriginalPath(for: asset.id, fileName: asset.fileName)
        if Self.isRegularFile(legacy) { return legacy }
        return originalFile(forID: asset.id)
    }

    public func hasStoredOriginal(for asset: AssetRecord) -> Bool {
        storedOriginal(for: asset) != nil
    }

    public func cachedOriginal(for asset: AssetRecord) -> URL? {
        cachedOriginal(for: asset, refreshBookmark: true)
    }

    func cachedOriginal(for asset: AssetRecord, refreshBookmark: Bool) -> URL? {
        storedOriginal(for: asset) ?? resolvedLinkedOriginal(for: asset, refreshBookmark: refreshBookmark)
    }

    func originalSiblingNames(for asset: AssetRecord) -> Set<String> {
        originalMutations.withLock {
            let originalName = storedOriginal(for: asset)?.lastPathComponent
            let names = (try? FileManager.default.contentsOfDirectory(atPath: originalDirectory(for: asset.id).path)) ?? []
            return Set(names.lazy.filter { $0 != originalName }.map { $0.lowercased() })
        }
    }

    func renameCachedOriginal(from asset: AssetRecord, to renamed: AssetRecord) throws {
        try originalMutations.withLock {
            guard let source = storedOriginal(for: asset) else { return }
            let destination = originalPath(for: renamed)
            guard source != destination else { return }

            let directory = originalDirectory(for: asset.id)
            let displaced = try prepareOriginalDirectory(directory)
            recentInternalWrites.stamp(asset.id)
            defer { originalIndex.invalidate() }
            // If an extensionless legacy file occupied the directory path, its backup is the source.
            try FileManager.default.moveItem(at: displaced ?? source, to: destination)
        }
    }

    func installOriginal(_ source: URL, for asset: AssetRecord, moveSource: Bool = false) throws -> URL {
        let destination = originalPath(for: asset)
        if source == destination ||
            (Self.isRegularFile(destination) && source.resolvingSymlinksInPath() == destination.resolvingSymlinksInPath()) {
            return destination
        }
        let fm = FileManager.default
        let temporary = moveSource ? source : staging.appending(path: UUID().uuidString)
        defer { if !moveSource { try? fm.removeItem(at: temporary) } }
        if !moveSource { try fm.copyItem(at: source, to: temporary) }

        return try originalMutations.withLock {
            let previous = storedOriginal(for: asset)
            let directory = originalDirectory(for: asset.id)
            recentInternalWrites.stamp(asset.id)
            defer { originalIndex.invalidate() }
            if Self.isRegularFile(destination), !Self.isUnpreservedOriginal(destination) {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
            }
            let sourceIsExtensionlessLegacy = moveSource && temporary.resolvingSymlinksInPath().path
                == directory.resolvingSymlinksInPath().path
            let displacedLegacy = try prepareOriginalDirectory(directory)
            let installSource = sourceIsExtensionlessLegacy ? (displacedLegacy ?? temporary) : temporary
            if Self.isRegularFile(destination) {
                _ = try fm.replaceItemAt(destination, withItemAt: installSource)
            } else {
                try fm.moveItem(at: installSource, to: destination)
            }
            if let displacedLegacy { try? removeIfPresent(displacedLegacy) }
            if let previous, previous.path != directory.path, previous != destination {
                try? removeIfPresent(previous)
            }
            return destination
        }
    }

    func migrateLegacyOriginals(_ assets: [(id: UUID, fileName: String)]) -> (moved: Int, failed: Int) {
        let fm = FileManager.default
        var moved = 0
        var failed = 0
        defer { invalidateOriginalIndex() }

        // Snapshot alternate legacy names before per-asset directory writes invalidate root metadata.
        guard let locations = try? storedOriginalLocations() else { return (0, 1) }
        let flatFiles = locations.filter { !$0.isDirectory }
        let legacyByID = Dictionary(flatFiles.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
        for (id, fileName) in assets {
            guard !Task.isCancelled else { break }
            do {
                let didMove = try originalMutations.withLock {
                    let exactLegacy = legacyOriginalPath(for: id, fileName: fileName)
                    guard let source = Self.isRegularFile(exactLegacy) ? exactLegacy : legacyByID[id],
                          Self.isRegularFile(source) else { return false }
                    let directory = originalDirectory(for: id)
                    let destination = directory.appending(path: Self.storageFileName(for: fileName))
                    recentInternalWrites.stamp(id)
                    let displacedLegacy = try prepareOriginalDirectory(directory)
                    let legacy = source.lastPathComponent == id.uuidString ? (displacedLegacy ?? source) : source
                    if Self.isRegularFile(destination) {
                        guard Self.isUnpreservedOriginal(destination) else {
                            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
                        }
                        try fm.removeItem(at: legacy)
                        return false
                    }
                    try fm.moveItem(at: legacy, to: destination)
                    return true
                }
                if didMove { moved += 1 }
            } catch {
                failed += 1
            }
        }
        return (moved, failed)
    }

    private func prepareOriginalDirectory(_ directory: URL) throws -> URL? {
        let fm = FileManager.default
        var displacedLegacy: URL?
        let flatPath = originals.appending(path: directory.lastPathComponent, directoryHint: .notDirectory)
        // An extensionless legacy original occupies the directory's future path. Keep it discoverable
        // as a flat entry until the new original is in place, including after an interrupted migration.
        if Self.isRegularFile(flatPath) {
            let backup = originals.appending(path: directory.lastPathComponent + ".readable-originals-legacy")
            try fm.moveItem(at: flatPath, to: backup)
            displacedLegacy = backup
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard Self.isDirectory(directory) else { throw CocoaError(.fileWriteInvalidFileName) }
        return displacedLegacy
    }

    private func isInsideOriginalsDirectory(_ url: URL) -> Bool {
        let rootPath = originals.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(prefix)
    }

    func removeOriginalEntry(at url: URL) throws {
        try originalMutations.withLock {
            defer { originalIndex.invalidate() }
            guard isInsideOriginalsDirectory(url), Self.isRegularFile(url) else { throw CocoaError(.fileNoSuchFile) }
            let parent = url.deletingLastPathComponent()
            let isInOriginalDirectory = parent.deletingLastPathComponent().resolvingSymlinksInPath().path
                == originals.resolvingSymlinksInPath().path
            if isInOriginalDirectory, let id = UUID(uuidString: parent.lastPathComponent) {
                recentInternalWrites.stamp(id)
                guard Self.isUnpreservedOriginal(url) else { throw CocoaError(.fileNoSuchFile) }
                let siblings = try FileManager.default.contentsOfDirectory(atPath: parent.path)
                    .filter { $0 != url.lastPathComponent && Self.isOriginalCandidate(name: $0) }
                if !siblings.isEmpty {
                    let preserved = (Self.preservedSiblingNames(in: parent) ?? []).union(siblings.map { $0.lowercased() })
                    try JSONEncoder().encode(preserved).write(to: Self.preservedSiblingList(in: parent), options: .atomic)
                }
                try unlinkOriginalFileIfPresent(url)
                if siblings.isEmpty { try removeOriginalDirectoryIfOnlyJunk(parent) }
            } else {
                if let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) {
                    recentInternalWrites.stamp(id)
                }
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    func removeFiles(for asset: AssetRecord, trash: (URL) throws -> Void = Self.trashOriginalSibling) {
        originalMutations.withLock {
            recentInternalWrites.stamp(asset.id)
            linkedResolutionCache.remove(asset.id)
            defer { originalIndex.invalidate() }
            let legacy = legacyOriginalPath(for: asset.id, fileName: asset.fileName)
            if let flat = Self.isRegularFile(legacy) ? legacy : indexedLegacyOriginal(for: asset.id) {
                try? removeIfPresent(flat)
            }
            try? removeOriginalDirectory(originalDirectory(for: asset.id), fileName: asset.fileName, trash: trash)
            try? removeIfPresent(linkedDescriptorPath(for: asset.id))
        }
        try? removeDerivedFiles(for: asset.id)
    }

    func removeFiles(forIDs ids: Set<UUID>, fileNames: [UUID: String]) throws {
        try originalMutations.withLock {
            defer { originalIndex.invalidate() }
            for id in ids {
                recentInternalWrites.stamp(id)
                linkedResolutionCache.remove(id)
                try? removeIfPresent(linkedDescriptorPath(for: id))
            }
            for entry in try storedOriginalLocations() where ids.contains(entry.id) {
                if entry.isDirectory {
                    try removeOriginalDirectory(entry.url, fileName: fileNames[entry.id], trash: Self.trashOriginalSibling)
                } else {
                    try removeIfPresent(entry.url)
                }
            }
        }
        for id in ids {
            try removeDerivedFiles(for: id)
        }
    }

    private static func trashOriginalSibling(_ url: URL) throws {
        #if os(macOS)
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        #else
        // Other apps cannot save into the iOS app container (no opening in place), so every file here
        // belongs to the deleted asset.
        try FileManager.default.removeItem(at: url)
        #endif
    }

    private func removeOriginalDirectory(_ directory: URL, fileName: String?, trash: (URL) throws -> Void) throws {
        guard Self.isDirectory(directory) else { return }
        if let fileName, !fileName.isEmpty {
            let exact = directory.appending(path: Self.storageFileName(for: fileName))
            if Self.isUnpreservedOriginal(exact) { try unlinkOriginalFileIfPresent(exact) }
        }
        let fm = FileManager.default
        for url in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where Self.isOriginalCandidate(name: url.lastPathComponent) {
            do { try trash(url) }
            catch { return } // Leave the directory and remaining files in place if Trash is unavailable.
        }
        try removeOriginalDirectoryIfOnlyJunk(directory)
    }

    private func removeOriginalDirectoryIfOnlyJunk(_ directory: URL) throws {
        let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        guard entries.allSatisfy({ !Self.isOriginalCandidate(name: $0.lastPathComponent) }) else { return }
        for entry in entries where !Self.isDirectory(entry) {
            try unlinkOriginalFileIfPresent(entry)
        }
        // A concurrent Save As or a nested user directory must survive cleanup.
        try directory.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileWriteInvalidFileName) }
            guard rmdir(path) != 0 else { return }
            let code = errno
            if code != ENOTEMPTY && code != EEXIST && code != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
    }

    private func unlinkOriginalFileIfPresent(_ url: URL) throws {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileWriteInvalidFileName) }
            guard unlink(path) != 0 else { return }
            let code = errno
            if code != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
    }

    private func derivedThumbnailPaths(_ id: UUID) -> [URL] {
        [thumbnailPath(id), alphaThumbnailPath(id),
         thumbnailPath(id, tier: .preview1400), alphaThumbnailPath(id, tier: .preview1400)]
    }

    func publishRefreshedThumbnails(for id: UUID, staged: MediaPipeline) throws {
        defer { thumbnailBytesCache.invalidate() }
        let fm = FileManager.default
        let backup = staged.directory.appending(path: "PreviousThumbnails", directoryHint: .isDirectory)
        let pending = staged.directory.appending(path: "PreparingBackup", directoryHint: .isDirectory)
        try fm.createDirectory(at: pending, withIntermediateDirectories: false)
        let destinations = derivedThumbnailPaths(id)
        for (index, destination) in destinations.enumerated() where Self.fileExistsFast(destination) {
            try fm.copyItem(at: destination, to: pending.appending(path: String(index)))
        }
        // The completed backup is the rollback marker, including when no previous thumbnails existed.
        try fm.moveItem(at: pending, to: backup)
        for (source, destination) in zip(staged.derivedThumbnailPaths(id), destinations) {
            try replaceDerivedThumbnail(at: destination, from: source)
        }
        if staged.checkedOpaqueAlpha.contains(id) { checkedOpaqueAlpha.insert(id) }
        else { checkedOpaqueAlpha.remove(id) }
    }

    func restoreThumbnailsAfterFailedRefresh(for id: UUID, staged: MediaPipeline) {
        defer { thumbnailBytesCache.invalidate() }
        let backup = staged.directory.appending(path: "PreviousThumbnails", directoryHint: .isDirectory)
        guard Self.isDirectory(backup) else { return }
        for (index, destination) in derivedThumbnailPaths(id).enumerated() {
            try? replaceDerivedThumbnail(at: destination, from: backup.appending(path: String(index)))
        }
        checkedOpaqueAlpha.remove(id)
    }

    private func replaceDerivedThumbnail(at destination: URL, from source: URL) throws {
        if Self.fileExistsFast(source) {
            try Data(contentsOf: source).write(to: destination, options: .atomic)
        } else {
            try removeIfPresent(destination)
        }
    }

    private func removeDerivedFiles(for id: UUID) throws {
        defer { thumbnailBytesCache.invalidate() }
        for tier in [ThumbnailTier.grid520, .preview1400] {
            try removeIfPresent(thumbnailPath(id, tier: tier))
            try removeIfPresent(alphaThumbnailPath(id, tier: tier))
        }
        checkedOpaqueAlpha.remove(id)
        try removeAllClipThumbnails(for: id)
    }

    private func removeIfPresent(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    struct DigestedSnapshot: Sendable {
        let url: URL
        let sha256: String
        let md5: String
        let bytes: Int64

        func cleanup() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Creates an isolated, immutable snapshot of `sourceURL` inside `stagingDirectory` and computes
    /// `(sha256, md5, bytes)` over those exact snapshot bytes so later uploads cannot observe a
    /// concurrent external edit (TOCTOU) between hashing and transfer.
    static func createDigestedSnapshot(from sourceURL: URL, in stagingDirectory: URL) throws -> DigestedSnapshot {
        let resolvedSource = sourceURL.resolvingSymlinksInPath()
        // Always use a fixed short ASCII name (45 bytes) so arbitrarily long user filenames or
        // extensions can never trigger `ENAMETOOLONG` (> 255 bytes on APFS) during staging.
        let snapshotURL = stagingDirectory.appending(path: "\(UUID().uuidString).snapshot")

        var st = stat()
        let protectedFlags = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
        let canClone = resolvedSource.withUnsafeFileSystemRepresentation { src -> Bool in
            guard let src, stat(src, &st) == 0 else { return false }
            let isRegular = (st.st_mode & S_IFMT) == S_IFREG
            let hasProtectedFlags = (st.st_flags & protectedFlags) != 0
            return isRegular && !hasProtectedFlags
        }
        if canClone {
            let cloneResult = resolvedSource.withUnsafeFileSystemRepresentation { src in
                snapshotURL.withUnsafeFileSystemRepresentation { dst in
                    guard let src, let dst else { return Int32(-1) }
                    return clonefile(src, dst, 0)
                }
            }
            if cloneResult == 0 {
                do {
                    let digest = try digests(snapshotURL)
                    return DigestedSnapshot(
                        url: snapshotURL,
                        sha256: digest.sha256,
                        md5: digest.md5,
                        bytes: digest.bytes
                    )
                } catch {
                    try? FileManager.default.removeItem(at: snapshotURL)
                    throw error
                }
            }
            try? FileManager.default.removeItem(at: snapshotURL)
        }

        do {
            let reader = try FileHandle(forReadingFrom: resolvedSource)
            defer { try? reader.close() }
            guard FileManager.default.createFile(
                atPath: snapshotURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: snapshotURL])
            }
            let writer = try FileHandle(forWritingTo: snapshotURL)
            var writerClosed = false
            defer {
                if !writerClosed { try? writer.close() }
            }
            var sha = SHA256()
            var md5 = Insecure.MD5()
            var size: Int64 = 0
            while let chunk = try reader.read(upToCount: 1_048_576), !chunk.isEmpty {
                try writer.write(contentsOf: chunk)
                sha.update(data: chunk)
                md5.update(data: chunk)
                size += Int64(chunk.count)
            }
            writerClosed = true
            try writer.close()
            return DigestedSnapshot(
                url: snapshotURL,
                sha256: hex(sha.finalize()),
                md5: hex(md5.finalize()),
                bytes: size
            )
        } catch {
            try? FileManager.default.removeItem(at: snapshotURL)
            throw error
        }
    }

    static func digests(_ url: URL) throws -> (sha256: String, md5: String, bytes: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256()
        var md5 = Insecure.MD5()
        var size: Int64 = 0
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            sha.update(data: data)
            md5.update(data: data)
            size += Int64(data.count)
        }
        return (hex(sha.finalize()), hex(md5.finalize()), size)
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func mimeType(fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if let utMime = UTType(filenameExtension: ext)?.preferredMIMEType {
            return utMime
        }
        switch ext {
        case "doc": return "application/msword"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "docm": return "application/vnd.ms-word.document.macroEnabled.12"
        case "xls": return "application/vnd.ms-excel"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "xlsm": return "application/vnd.ms-excel.sheet.macroEnabled.12"
        case "xlsb": return "application/vnd.ms-excel.sheet.binary.macroEnabled.12"
        case "ppt", "pps": return "application/vnd.ms-powerpoint"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "pptm": return "application/vnd.ms-powerpoint.presentation.macroEnabled.12"
        case "ppsx": return "application/vnd.openxmlformats-officedocument.presentationml.slideshow"
        case "odt": return "application/vnd.oasis.opendocument.text"
        case "ods": return "application/vnd.oasis.opendocument.spreadsheet"
        case "odp": return "application/vnd.oasis.opendocument.presentation"
        case "rtf": return "application/rtf"
        case "epub": return "application/epub+zip"
        case "ofd": return "application/ofd"
        case "wps": return "application/vnd.ms-works"
        case "et": return "application/vnd.ms-excel"
        case "dps": return "application/vnd.ms-powerpoint"
        case "tsv": return "text/tab-separated-values"
        case "log", "ini": return "text/plain"
        case "xml": return "application/xml"
        case "webm": return "video/webm"
        case "mov": return "video/quicktime"
        default: return "application/octet-stream"
        }
    }

    struct Import: Sendable {
        var asset: AssetRecord
        let original: URL
        var parsedDocument: DocumentParserEngine.ParsedDocumentBundle?
    }

    @concurrent
    func ingest(_ input: CaptureInput, folderID: UUID?, id: UUID = UUID()) async throws -> Import {
        if case .linkedFileURL(let url) = input {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let resolvedSource = url.resolvingSymlinksInPath().standardizedFileURL
            guard try resolvedSource.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw LibraryDatabaseError("Select a regular file to import.")
            }
            let cleanedFileName = Self.cleanFileName(url.lastPathComponent)
            let ext = (cleanedFileName as NSString).pathExtension
            let mime = Self.mimeType(fileName: cleanedFileName)
            let digests = try Self.digests(resolvedSource)
            var asset = AssetRecord(
                id: id,
                title: (cleanedFileName as NSString).deletingPathExtension,
                fileName: cleanedFileName,
                folderID: folderID,
                contentHash: digests.sha256,
                mediaKind: MediaKind.detect(fileExtension: ext, mimeType: mime),
                mimeType: mime,
                fileSizeBytes: digests.bytes,
                isLocalOriginalCached: true,
                linkedOriginalPath: resolvedSource.path
            )
            let parsedDoc = try await render(resolvedSource, for: &asset, preferredTitle: nil)
            try saveLinkedOriginal(resolvedSource, bookmarkTarget: url, for: id)
            return Import(asset: asset, original: resolvedSource, parsedDocument: parsedDoc)
        }

        let temp = staging.appending(path: id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        var title: String?
        var notes = ""
        var source: URL?
        let file: URL
        switch input {
        case .fileURL(let url), .linkedFileURL(let url):
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let source = url.resolvingSymlinksInPath()
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw LibraryDatabaseError("Select a regular file to import.")
            }
            file = temp.appending(path: Self.cleanFileName(url.lastPathComponent))
            try FileManager.default.copyItem(at: source, to: file)
        case .imageData(let data, let name, let sourceURL):
            let name = Self.cleanFileName(name)
            let type = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
                .flatMap(CGImageSourceGetType).flatMap { UTType($0 as String) }
            let given = (name as NSString).pathExtension
            let filename: String
            if given.isEmpty {
                filename = name + "." + (type?.preferredFilenameExtension ?? "png")
            } else if let type, let extensionForType = type.preferredFilenameExtension,
                      UTType(filenameExtension: given) != type, !(given.lowercased() == "apng" && type == .png) {
                filename = (name as NSString).deletingPathExtension + "." + extensionForType
            } else {
                filename = name
            }
            file = temp.appending(path: filename)
            source = sourceURL.flatMap(URL.init(string:))
            try data.write(to: file)
        case .webURL(let url, let suppliedTitle, let suppliedNotes):
            guard WebBookmark.isWebURL(url) else {
                throw LibraryDatabaseError("Unsupported bookmark URL scheme.")
            }
            source = url
            title = suppliedTitle
            notes = suppliedNotes ?? ""
            file = temp.appending(path: Self.cleanName(suppliedTitle ?? url.host() ?? "Bookmark") + ".webloc")
            let data = try PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
            try data.write(to: file)
        case .textSnippet(let name, let text, let sourceURL):
            title = name
            source = sourceURL.flatMap(URL.init(string:))
            file = temp.appending(path: Self.cleanName(name) + ".md")
            try Data(text.utf8).write(to: file)
        case .colorSwatch(let hex, let name):
            let color = LabColor.fromHex(hex)
            title = name ?? color.hex
            file = temp.appending(path: Self.cleanName(title ?? "Swatch") + ".png")
            guard let image = MediaArtwork.swatch(color), let data = MediaArtwork.encode(image, type: .png) else {
                throw LibraryDatabaseError("Could not render color swatch.")
            }
            try data.write(to: file)
        case .socialBookmark(let post, _, _):
            let resolved = ResolvedSocialPost(
                metadata: post,
                primaryMediaDownloadURL: nil,
                primaryMediaKind: nil,
                primaryThumbnailURL: nil
            )
            title = resolved.shortTitle
            notes = post.bodyText
            source = URL(string: post.originalURL)
            file = temp.appending(path: Self.cleanName(resolved.shortTitle) + ".md")
            try Data(resolved.markdownDocument.utf8).write(to: file)
        }

        let mime = Self.mimeType(fileName: file.lastPathComponent)
        let digests = try Self.digests(file)
        var asset = AssetRecord(
            id: id, title: title ?? file.deletingPathExtension().lastPathComponent, fileName: file.lastPathComponent,
            folderID: folderID, contentHash: digests.sha256, mediaKind: MediaKind.detect(fileExtension: file.pathExtension, mimeType: mime),
            mimeType: mime, fileSizeBytes: digests.bytes, sourceURL: source?.absoluteString,
            sourceDomain: source?.host(), notes: notes, isLocalOriginalCached: true
        )
        let parsedDoc = try await render(file, for: &asset, preferredTitle: title)
        return Import(asset: asset, original: try installOriginal(file, for: asset, moveSource: true), parsedDocument: parsedDoc)
    }

    /// Creates a `.webloc` web bookmark asset from an already-resolved `WebBookmark` in a single pass
    /// (zero redundant HTTP fetch) and writes high-DPI Retina thumbnails (`720px` grid + `1400px` preview).
    @concurrent
    func ingestPreResolvedWebPage(
        url: URL,
        title: String,
        notes: String,
        domain: String,
        poster: CGImage,
        folderID: UUID?,
        id: UUID = UUID()
    ) async throws -> Import {
        guard WebBookmark.isWebURL(url) else {
            throw LibraryDatabaseError("Unsupported bookmark URL scheme.")
        }
        let temp = staging.appending(path: id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }

        let file = temp.appending(path: Self.cleanName(title.isEmpty ? domain : title) + ".webloc")
        let plistData = try PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
        try plistData.write(to: file)

        let mime = Self.mimeType(fileName: file.lastPathComponent)
        let digests = try Self.digests(file)
        var asset = AssetRecord(
            id: id,
            title: title.isEmpty ? domain : title,
            fileName: file.lastPathComponent,
            folderID: folderID,
            contentHash: digests.sha256,
            mediaKind: .webBookmark,
            mimeType: mime,
            fileSizeBytes: digests.bytes,
            sourceURL: url.absoluteString,
            sourceDomain: domain,
            notes: notes,
            isLocalOriginalCached: true
        )
        try writeCustomPoster(poster, for: &asset)
        return Import(asset: asset, original: try installOriginal(file, for: asset, moveSource: true))
    }

    @concurrent
    func refreshed(_ asset: AssetRecord, from file: URL) async throws -> AssetRecord {
        try await refreshed(asset, from: file, requiringValidSource: false).asset
    }

    @concurrent
    func refreshed(_ asset: AssetRecord, from file: URL, requiringValidSource: Bool) async throws -> Import {
        var result = asset
        var document: DocumentParserEngine.ParsedDocumentBundle?
        if requiringValidSource {
            result.mimeType = Self.mimeType(fileName: file.lastPathComponent)
            result.richMetadata?.photoExif = nil
            result.richMetadata?.aiGeneration = nil
            result.richMetadata?.textExcerpt = nil
        }
        // This result supplies incoming fields to the refresh merge. A failed probe must not
        // override a specification that arrived while the original was being read.
        result.richMetadata?.videoMetadata = nil
        if asset.mediaKind == .webBookmark, asset.hasAttachedVideoFile {
            let video = AVURLAsset(url: file)
            let metadata = await VideoTechnicalMetadataExtractor.extract(from: video)
            if let metadata {
                var rich = result.richMetadata ?? AssetRichMetadata()
                rich.videoMetadata = metadata
                result.richMetadata = rich
                result.durationSeconds = metadata.durationSeconds ?? result.durationSeconds
            }
            if thumbnailURL(for: asset.id, tier: .grid520) == nil,
               let poster = await Self.videoPosterFrame(video, duration: metadata?.durationSeconds) {
                try writeCustomPoster(poster, for: &result)
            }
        } else {
            document = try await render(
                file, for: &result, preferredTitle: asset.mediaKind == .webBookmark ? nil : asset.title,
                requiringValidSource: requiringValidSource
            )
        }
        return Import(asset: result, original: file, parsedDocument: document)
    }

    @discardableResult
    private func render(
        _ file: URL, for asset: inout AssetRecord, preferredTitle: String?, requiringValidSource: Bool = false
    ) async throws -> DocumentParserEngine.ParsedDocumentBundle? {
        let ext = (asset.fileName as NSString).pathExtension.lowercased()
        var render: MediaRender? = nil
        var parsedDocument: DocumentParserEngine.ParsedDocumentBundle? = nil
        var videoMetadata: VideoTechnicalMetadata?
        switch asset.mediaKind {
        case .image, .animatedImage:
            render = Self.raster(file)
            if ext == "png", let duration = render?.duration, duration > 0 { asset.mediaKind = .animatedImage }
            Self.attachExtractedImageMetadata(from: file, to: &asset)
        case .video:
            let video = AVURLAsset(url: file)
            videoMetadata = await VideoTechnicalMetadataExtractor.extract(from: video)
            if let metadata = videoMetadata {
                var rich = asset.richMetadata ?? AssetRichMetadata()
                rich.videoMetadata = metadata
                asset.richMetadata = rich
            }
            if let poster = await Self.videoPosterFrame(video, duration: videoMetadata?.durationSeconds) {
                render = MediaRender(poster, width: videoMetadata?.width, height: videoMetadata?.height, duration: videoMetadata?.durationSeconds)
            }
        case .webBookmark:
            let url = asset.sourceURL.flatMap(URL.init(string:)) ?? WebBookmark.url(in: file)
            asset.sourceURL = url?.absoluteString
            asset.sourceDomain = url.flatMap(WebURLParser.cleanDomain) ?? url?.host()
            // Skip duplicate fetch when specialized GitHub/Social resolvers immediately overwrite the bookmark.
            if let url, GitHubRepoURLParser.parse(url) == nil, SocialPostURLParser.parse(url) == nil {
                let bookmark = await WebBookmark.fetch(url, allowWebViewSnapshot: true)
                let resolvedTitle = preferredTitle ?? bookmark.title ?? WebBookmark.fallbackTitle(for: url)
                asset.title = resolvedTitle
                if asset.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let desc = bookmark.description, !desc.isEmpty {
                    asset.notes = desc
                }
                if let poster = bookmark.poster {
                    render = MediaRender(poster)
                } else if let card = MediaArtwork.webPageCard(
                    title: asset.title,
                    domain: asset.sourceDomain ?? url.host() ?? "web.link",
                    siteName: bookmark.siteName,
                    description: bookmark.description ?? asset.notes,
                    urlString: asset.sourceURL,
                    themeColorHex: bookmark.themeColorHex,
                    favicon: bookmark.favicon
                ) {
                    render = MediaRender(card)
                }
            }
        case .document:
            do {
                parsedDocument = try await DocumentParserEngine.parse(
                    fileURL: file,
                    assetID: asset.id,
                    preferredTitle: preferredTitle ?? asset.title,
                    performOCRIfScanned: requiringValidSource
                )
            } catch {
                if requiringValidSource { throw error }
            }
            var rich = asset.richMetadata ?? AssetRichMetadata()
            if var docMeta = parsedDocument?.richMetadata {
                // Preserve existing diffSummary if re-rendering an already-stacked version
                if docMeta.diffSummary == nil {
                    docMeta.diffSummary = rich.document?.diffSummary
                }
                rich.document = docMeta
            }
            let plain = parsedDocument?.payload.plainText ?? ""
            if !plain.isEmpty {
                rich.textExcerpt = String(plain.prefix(1_200))
            }
            rich.isMarkdown = (ext == "md" || ext == "markdown")
            asset.richMetadata = rich

            let excerptForAssetRecord = plain.isEmpty ? nil : String(plain.prefix(2_000))
            if ext == "pdf" {
                if let pdfRender = Self.pdf(file) {
                    render = MediaRender(
                        pdfRender.poster,
                        width: pdfRender.width,
                        height: pdfRender.height,
                        duration: pdfRender.duration,
                        text: excerptForAssetRecord ?? pdfRender.text
                    )
                } else if let ql = await Self.quickLook(file, scale: 2), ql.width >= 160, ql.height >= 160 {
                    render = MediaRender(ql.poster, width: ql.width, height: ql.height, text: excerptForAssetRecord)
                }
            } else if Self.isRichLayoutDocumentExtension(ext) {
                if let ql = await Self.quickLook(file, scale: 2), ql.width >= 160, ql.height >= 160 {
                    render = MediaRender(
                        ql.poster,
                        width: ql.width,
                        height: ql.height,
                        text: excerptForAssetRecord
                    )
                } else if let docCard = MediaArtwork.documentCard(
                    title: asset.title,
                    fileExtension: ext,
                    payload: parsedDocument?.payload,
                    firstPageImage: nil,
                    versionStack: rich.versionStack
                ) {
                    render = MediaRender(docCard, text: excerptForAssetRecord)
                }
            } else {
                if let docCard = MediaArtwork.documentCard(
                    title: asset.title,
                    fileExtension: ext,
                    payload: parsedDocument?.payload,
                    firstPageImage: nil,
                    versionStack: rich.versionStack
                ) {
                    render = MediaRender(docCard, text: excerptForAssetRecord)
                } else if let ql = await Self.quickLook(file, scale: 2), ql.width >= 160, ql.height >= 160 {
                    render = MediaRender(ql.poster, width: ql.width, height: ql.height, text: excerptForAssetRecord)
                }
            }
        case .designFile:
            render = Self.raster(file)
            if render == nil { render = await Self.quickLook(file) }
            if render == nil, ext == "svg" { render = SVGPreview.render(file).map { MediaRender($0) } }
            Self.attachExtractedImageMetadata(from: file, to: &asset)
        case .audio:
            let audio = await Self.audio(file)
            asset.durationSeconds = audio.duration
            asset.waveformPeaks = audio.peaks
        case .model3D:
            var rich = asset.richMetadata ?? AssetRichMetadata()
            rich.model3DFormat = ext.uppercased()
            asset.richMetadata = rich
            render = await Self.model3D(file, title: asset.title, format: ext)
        }
        if requiringValidSource, render == nil, videoMetadata == nil,
           !(asset.mediaKind == .audio && asset.durationSeconds != nil) {
            throw LibraryDatabaseError("无法读取「\(asset.fileName)」的新内容。")
        }
        if let render {
            asset.pixelWidth = render.width
            asset.pixelHeight = render.height
            asset.durationSeconds = render.duration
            if let text = render.text { asset.ocrText = text }
        }
        try autoreleasepool {
            guard let image = render?.poster ?? MediaArtwork.card(title: asset.title, label: asset.sourceDomain ?? asset.mediaKind.localizedLabel,
                                                                     text: asset.notes, waveform: asset.waveformPeaks),
                  let grid = MediaArtwork.resize(image, maxSide: 520),
                  let jpeg = MediaArtwork.encode(grid, type: .jpeg) else {
                throw LibraryDatabaseError("Could not render thumbnail for \(asset.fileName).")
            }
            if render == nil {
                asset.pixelWidth = videoMetadata?.width ?? image.width
                asset.pixelHeight = videoMetadata?.height ?? image.height
                if let duration = videoMetadata?.durationSeconds {
                    asset.durationSeconds = duration
                }
            }
            try jpeg.write(to: thumbnailPath(asset.id), options: .atomic)
            thumbnailBytesCache.invalidate()
            let previewPath = thumbnailPath(asset.id, tier: .preview1400)
            if max(image.width, image.height) > 520 {
                let previewImage: CGImage? = if max(image.width, image.height) <= 1_400 && MediaArtwork.isOpaque(image) {
                    image
                } else {
                    MediaArtwork.resize(image, maxSide: 1_400)
                }
                if let large = previewImage, let preview = MediaArtwork.encode(large, type: .jpeg) {
                    try preview.write(to: previewPath, options: .atomic)
                } else {
                    try removeIfPresent(previewPath)
                }
            } else {
                try removeIfPresent(previewPath)
            }
            let shouldCheckAlpha = (asset.mediaKind == .image || asset.mediaKind == .animatedImage || asset.mediaKind == .designFile)
                && Self.mayHaveAlphaExtension(fileName: asset.fileName)
            let hasTransparency = shouldCheckAlpha && MediaArtwork.hasTransparency(image)
            if asset.mediaKind != .audio {
                asset.dominantColors = ColorExtractor.extractDominantColors(from: hasTransparency ? image : grid)
            }
            if hasTransparency {
                try writeAlphaSidecars(for: image, assetID: asset.id)
            } else {
                if shouldCheckAlpha {
                    checkedOpaqueAlpha.insert(asset.id)
                }
                try removeAlphaSidecars(for: asset.id)
            }
        }
        return parsedDocument
    }

    private static func attachExtractedImageMetadata(from file: URL, to asset: inout AssetRecord) {
        let extracted = ImageMetadataExtractor.extract(from: file)
        guard extracted.photoExif != nil || extracted.aiGeneration != nil else { return }
        var rich = asset.richMetadata ?? AssetRichMetadata()
        if let exif = extracted.photoExif { rich.photoExif = exif }
        if let aiGen = extracted.aiGeneration { rich.aiGeneration = aiGen }
        asset.richMetadata = rich
    }

    static func cleanName(_ raw: String) -> String {
        let replaced = raw.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = String(replaced.prefix(140))
        return name.isEmpty || name == "." || name == ".." ? "Reference" : name
    }

    /// Sanitizes an incoming filename while preserving its trailing extension even when >140 chars.
    static func cleanFileName(_ raw: String) -> String {
        let replaced = raw.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !replaced.isEmpty, replaced != ".", replaced != ".." else { return "Reference" }
        let ns = replaced as NSString
        let ext = ns.pathExtension
        let validExt = !ext.isEmpty && ext.count <= 16 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if validExt {
            let rawStem = ns.deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            let maxStem = max(1, 140 - ext.count - 1)
            let stem = String(rawStem.prefix(maxStem)).trimmingCharacters(in: .whitespacesAndNewlines)
            let safeStem = (stem.isEmpty || stem == "." || stem == "..") ? "Reference" : stem
            return "\(safeStem).\(ext)"
        }
        let name = String(replaced.prefix(140)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "." || name == ".." ? "Reference" : name
    }

    static func raster(_ url: URL) -> MediaRender? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return raster(source)
    }

    static func raster(_ source: CGImageSource) -> MediaRender? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_400,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? image.width
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? image.height
        let count = CGImageSourceGetCount(source)
        var seconds = 0.0
        if count > 1 {
            for index in 0..<count {
                let frame = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
                if let gif = frame[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                    seconds += gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double
                        ?? gif[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
                } else if let png = frame[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
                    seconds += png[kCGImagePropertyAPNGUnclampedDelayTime] as? Double
                        ?? png[kCGImagePropertyAPNGDelayTime] as? Double ?? 0.1
                }
            }
        }
        let swapped = (5...8).contains(orientation)
        return MediaRender(image, width: swapped ? height : width, height: swapped ? width : height,
                           duration: seconds > 0 ? seconds : nil)
    }

    static func videoPosterFrame(_ url: URL) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let duration = try? await asset.load(.duration).seconds
        return await videoPosterFrame(asset, duration: duration)
    }

    private static func videoPosterFrame(_ asset: AVURLAsset, duration: Double?) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1_400, height: 1_400)
        let seconds = duration.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let time = CMTime(seconds: min(1, max(0, seconds * 0.15)), preferredTimescale: 600)
        return (try? await generator.image(at: time))?.image
    }

    private static func pdf(_ url: URL) -> MediaRender? {
        guard let document = PDFDocument(url: url), let page = document.page(at: 0),
              let reference = page.pageRef else { return nil }
        let bounds = page.bounds(for: .cropBox)
        let maxSide = max(bounds.width, bounds.height)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0, maxSide >= 1e-6 else { return nil }
        let scale = 1_400 / maxSide
        guard scale.isFinite, (bounds.width * scale).isFinite, (bounds.height * scale).isFinite else { return nil }
        let width = max(1, min(4_096, Int((bounds.width * scale).rounded())))
        let height = max(1, min(4_096, Int((bounds.height * scale).rounded())))
        guard let context = MediaArtwork.context(width: width, height: height) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.concatenate(reference.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(reference)
        guard let image = context.makeImage() else { return nil }
        let text = (0..<min(5, document.pageCount)).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
        let safeBoundsW = bounds.width < 1_000_000 ? Int(bounds.width.rounded()) : width
        let safeBoundsH = bounds.height < 1_000_000 ? Int(bounds.height.rounded()) : height
        return MediaRender(image, width: safeBoundsW, height: safeBoundsH,
                           text: String(text.prefix(8_000)))
    }

    static func quickLook(_ url: URL, scale: CGFloat = 2) async -> MediaRender? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 1_400, height: 1_400),
                                                    scale: scale, representationTypes: .thumbnail)
        let qlRender: MediaRender? = await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { image, _ in
                continuation.resume(returning: image.map { MediaRender($0.cgImage) })
            }
        }
        if let qlRender, qlRender.width >= 160, qlRender.height >= 160 {
            return qlRender
        }
        if let officeFallback = renderOfficeAttributedPage(url: url, ext: url.pathExtension) {
            return officeFallback
        }
        return qlRender
    }

    /// Renders page 1 of rich text / Word documents (`docx`, `doc`, `rtf`, `odt`) onto an opaque white
    /// A4 bitmap (`990 × 1400` px with `99pt` margins and `792 × 1120` text container) when `QLThumbnailGenerator`
    /// has no third-party Office thumbnail provider installed on macOS.
    static func renderOfficeAttributedPage(url: URL, ext: String? = nil) -> MediaRender? {
        #if canImport(AppKit)
        let resolvedExt = (ext ?? url.pathExtension).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["docx", "doc", "rtf", "odt"].contains(resolvedExt) else { return nil }
        return autoreleasepool {
            let pageWidth = 990
            let pageHeight = 1_400
            let margin: CGFloat = 99
            let containerSize = CGSize(width: 792, height: 1_120)
            let layoutScale: CGFloat = 1.65

            var renderedImage: CGImage?
            let aqua = NSAppearance(named: .aqua)
            let renderBlock = {
                guard let rawAttributed = try? NSAttributedString(url: url, options: [:], documentAttributes: nil),
                      !rawAttributed.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return
                }

                let mutable = NSMutableAttributedString(attributedString: rawAttributed)
                let fullRange = NSRange(location: 0, length: mutable.length)
                let defaultInk = NSColor(calibratedWhite: 0.10, alpha: 1.0)
                let defaultFont = NSFont.systemFont(ofSize: 12 * layoutScale)

                mutable.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
                    if let font = value as? NSFont {
                        let scaledSize = max(14, min(72, font.pointSize * layoutScale))
                        let scaledFont = NSFontManager.shared.convert(font, toSize: scaledSize)
                        mutable.addAttribute(.font, value: scaledFont, range: range)
                    } else {
                        mutable.addAttribute(.font, value: defaultFont, range: range)
                    }
                }
                mutable.enumerateAttribute(.foregroundColor, in: fullRange, options: []) { value, range, _ in
                    if value == nil {
                        mutable.addAttribute(.foregroundColor, value: defaultInk, range: range)
                    }
                }
                mutable.enumerateAttribute(.paragraphStyle, in: fullRange, options: []) { value, range, _ in
                    if let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
                        style.firstLineHeadIndent *= layoutScale
                        style.headIndent *= layoutScale
                        style.tailIndent *= layoutScale
                        style.paragraphSpacing *= layoutScale
                        style.paragraphSpacingBefore *= layoutScale
                        style.lineSpacing = max(style.lineSpacing * layoutScale, 4)
                        if style.minimumLineHeight > 0 { style.minimumLineHeight *= layoutScale }
                        if style.maximumLineHeight > 0 { style.maximumLineHeight *= layoutScale }
                        mutable.addAttribute(.paragraphStyle, value: style, range: range)
                    } else {
                        let fallbackStyle = NSMutableParagraphStyle()
                        fallbackStyle.lineSpacing = 5
                        fallbackStyle.paragraphSpacing = 8
                        mutable.addAttribute(.paragraphStyle, value: fallbackStyle, range: range)
                    }
                }

                let textStorage = NSTextStorage(attributedString: mutable)
                let layoutManager = NSLayoutManager()
                let textContainer = NSTextContainer(size: containerSize)
                textContainer.lineFragmentPadding = 0
                layoutManager.addTextContainer(textContainer)
                textStorage.addLayoutManager(layoutManager)
                layoutManager.ensureLayout(for: textContainer)

                let glyphRange = layoutManager.glyphRange(for: textContainer)
                guard glyphRange.length > 0,
                      let cgCtx = MediaArtwork.context(width: pageWidth, height: pageHeight) else {
                    return
                }

                cgCtx.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
                cgCtx.fill(CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))

                cgCtx.saveGState()
                cgCtx.translateBy(x: 0, y: CGFloat(pageHeight))
                cgCtx.scaleBy(x: 1, y: -1)

                let previousContext = NSGraphicsContext.current
                let nsContext = NSGraphicsContext(cgContext: cgCtx, flipped: true)
                NSGraphicsContext.current = nsContext
                let origin = NSPoint(x: margin, y: margin)
                layoutManager.drawBackground(forGlyphRange: glyphRange, at: origin)
                layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: origin)
                NSGraphicsContext.current = previousContext
                cgCtx.restoreGState()

                renderedImage = cgCtx.makeImage()
            }

            if let aqua {
                aqua.performAsCurrentDrawingAppearance(renderBlock)
            } else {
                renderBlock()
            }

            guard let image = renderedImage else { return nil }
            return MediaRender(image, width: pageWidth, height: pageHeight)
        }
        #else
        return nil
        #endif
    }

    func writeCustomPoster(_ image: CGImage, for asset: inout AssetRecord) throws {
        defer { thumbnailBytesCache.invalidate() }
        try autoreleasepool {
            guard let grid = MediaArtwork.resize(image, maxSide: 720),
                  let jpeg = MediaArtwork.encode(grid, type: .jpeg) else {
                throw LibraryDatabaseError("Could not encode custom poster thumbnail for \(asset.fileName).")
            }
            asset.pixelWidth = image.width
            asset.pixelHeight = image.height
            try jpeg.write(to: thumbnailPath(asset.id), options: .atomic)
            thumbnailBytesCache.invalidate()
            let previewPath = thumbnailPath(asset.id, tier: .preview1400)
            if max(image.width, image.height) > 720 {
                let previewImage: CGImage? = if max(image.width, image.height) <= 1_400 && MediaArtwork.isOpaque(image) {
                    image
                } else {
                    MediaArtwork.resize(image, maxSide: 1_400)
                }
                if let large = previewImage, let preview = MediaArtwork.encode(large, type: .jpeg) {
                    try preview.write(to: previewPath, options: .atomic)
                } else {
                    try removeIfPresent(previewPath)
                }
            } else {
                try removeIfPresent(previewPath)
            }
            asset.dominantColors = ColorExtractor.extractDominantColors(from: grid)
            try removeAlphaSidecars(for: asset.id)
        }
    }

    private static func model3D(_ url: URL, title: String, format: String) async -> MediaRender? {
        if let ql = await quickLook(url) {
            return ql
        }
        if let rendered = renderModelIOSnapshot(url) {
            return MediaRender(rendered)
        }
        if let card = MediaArtwork.model3DCard(title: title, format: format) {
            return MediaRender(card)
        }
        return nil
    }

    private static func renderModelIOSnapshot(_ url: URL) -> CGImage? {
        let mdlAsset = MDLAsset(url: url)
        guard mdlAsset.count > 0 else { return nil }
        let scene = SCNScene(mdlAsset: mdlAsset)
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = scene
        renderer.autoenablesDefaultLighting = true
        let (center, radius) = scene.rootNode.boundingSphere
        let camNode = SCNNode()
        camNode.camera = SCNCamera()
        camNode.camera?.automaticallyAdjustsZRange = true
        let dist = max(CGFloat(radius) * 2.6, 2.0)
        let cx = CGFloat(center.x) + dist * 0.6
        let cy = CGFloat(center.y) + dist * 0.45
        let cz = CGFloat(center.z) + dist * 0.85
        camNode.position = SCNVector3(cx, cy, cz)
        camNode.look(at: center)
        scene.rootNode.addChildNode(camNode)
        renderer.pointOfView = camNode
        let snapshot = renderer.snapshot(atTime: 0, with: CGSize(width: 900, height: 900), antialiasingMode: .multisampling4X)
        #if canImport(AppKit)
        return snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #elseif canImport(UIKit)
        return snapshot.cgImage
        #else
        return nil
        #endif
    }

    private static func audio(_ url: URL) async -> (duration: Double?, peaks: [Float]) {
        let asset = AVURLAsset(url: url)
        let loadedDuration = try? await asset.load(.duration).seconds
        let cleanDuration = loadedDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let file = try? AVAudioFile(forReading: url),
           let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_192),
           file.length > 0 {
            let frameCount = file.length
            let bars = 48
            var peaks = [Float](repeating: 0, count: bars)
            var offset: AVAudioFramePosition = 0
            while offset < frameCount {
                guard (try? file.read(into: buffer)) != nil, let channels = buffer.floatChannelData,
                      buffer.frameLength > 0 else { break }
                for frame in 0..<Int(buffer.frameLength) {
                    let bin = min(bars - 1, Int((offset + Int64(frame)) * Int64(bars) / frameCount))
                    for channel in 0..<Int(buffer.format.channelCount) {
                        peaks[bin] = max(peaks[bin], min(1, abs(channels[channel][frame])))
                    }
                }
                offset += Int64(buffer.frameLength)
            }
            let fallbackDuration: Double? = {
                let rate = file.fileFormat.sampleRate
                guard rate.isFinite, rate > 0 else { return nil }
                let secs = Double(frameCount) / rate
                return secs.isFinite && secs > 0 ? secs : nil
            }()
            return (cleanDuration ?? fallbackDuration, peaks)
        }
        // Fallback via AVAssetReader for compressed formats AVAudioFile may not decode directly
        if let track = try? await asset.loadTracks(withMediaType: .audio).first,
           let reader = try? AVAssetReader(asset: asset) {
            let outputSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
            if reader.canAdd(output) {
                reader.add(output)
                if reader.startReading() {
                    var samples: [Float] = []
                    samples.reserveCapacity(4096)
                    while let sampleBuffer = output.copyNextSampleBuffer(),
                          let block = CMSampleBufferGetDataBuffer(sampleBuffer) {
                        let length = CMBlockBufferGetDataLength(block)
                        let floatCount = length / MemoryLayout<Float>.size
                        let byteCount = floatCount * MemoryLayout<Float>.size
                        if floatCount > 0 {
                            var chunk = [Float](repeating: 0, count: floatCount)
                            let status: OSStatus = chunk.withUnsafeMutableBytes { ptr in
                                guard let base = ptr.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
                                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: base)
                            }
                            guard status == kCMBlockBufferNoErr else { continue }
                            let strideStep = max(1, floatCount / 64)
                            var peak: Float = 0
                            for i in stride(from: 0, to: floatCount, by: strideStep) {
                                peak = max(peak, min(1, abs(chunk[i])))
                            }
                            samples.append(peak)
                        }
                        if samples.count >= 4096 { break }
                    }
                    if !samples.isEmpty {
                        let bars = 48
                        var peaks = [Float](repeating: 0, count: bars)
                        for (idx, val) in samples.enumerated() {
                            let bin = min(bars - 1, idx * bars / samples.count)
                            peaks[bin] = max(peaks[bin], val)
                        }
                        return (cleanDuration, peaks)
                    }
                }
            }
        }
        return (cleanDuration, [])
    }

    func thumbnailBytes() -> Int64 {
        thumbnailBytesCache.totalBytes(thumbnails: thumbnails, previews: previews)
    }

    private func storedOriginalLocations() throws -> [(id: UUID, url: URL, isDirectory: Bool)] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        let locations = try FileManager.default.contentsOfDirectory(at: originals, includingPropertiesForKeys: Array(keys))
        return locations.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            if values.isDirectory == true, let id = UUID(uuidString: url.lastPathComponent) {
                return (id, url, true)
            }
            if values.isRegularFile == true, let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) {
                return (id, url, false)
            }
            return nil
        }
    }

    private typealias OriginalEntry = (id: UUID, url: URL, bytes: Int64)

    private func scanOriginalEntries() -> (resolved: [OriginalEntry], needsName: [(id: UUID, files: [URL])]) {
        var resolved: [OriginalEntry] = []
        var needsName: [(id: UUID, files: [URL])] = []
        originals.withUnsafeFileSystemRepresentation { rootPath in
            guard let rootPath, let rootDir = opendir(rootPath) else { return }
            defer { closedir(rootDir) }
            let rootFD = dirfd(rootDir)
            while let entryPtr = readdir(rootDir) {
                let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { String(cString: $0) }
                }
                if name == "." || name == ".." || name.hasPrefix(".") { continue }
                let dType = Int32(entryPtr.pointee.d_type)
                var isDir = (dType == DT_DIR)
                var isReg = (dType == DT_REG)
                var entryStat = stat()
                var hasStat = false
                if !isDir && !isReg {
                    if fstatat(rootFD, name, &entryStat, 0) == 0 {
                        hasStat = true
                        let mode = entryStat.st_mode & S_IFMT
                        isDir = (mode == S_IFDIR)
                        isReg = (mode == S_IFREG)
                    }
                }
                if isDir {
                    guard let id = UUID(uuidString: name) else { continue }
                    let childFD = openat(rootFD, name, O_RDONLY | O_DIRECTORY)
                    guard childFD >= 0 else { continue }
                    guard let childDir = fdopendir(childFD) else {
                        close(childFD)
                        continue
                    }
                    defer { closedir(childDir) }
                    var hasPreservedMarker = false
                    var regularNames: [String] = []
                    while let childPtr = readdir(childDir) {
                        let childName = withUnsafePointer(to: &childPtr.pointee.d_name) { ptr in
                            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { String(cString: $0) }
                        }
                        if childName == "." || childName == ".." { continue }
                        if childName == ".charkle-preserved-siblings" {
                            hasPreservedMarker = true
                            break
                        }
                        let cType = Int32(childPtr.pointee.d_type)
                        var childIsReg = (cType == DT_REG)
                        if cType == DT_UNKNOWN {
                            var cStat = stat()
                            if fstatat(childFD, childName, &cStat, 0) == 0 {
                                childIsReg = ((cStat.st_mode & S_IFMT) == S_IFREG)
                            }
                        }
                        if childIsReg {
                            regularNames.append(childName)
                        }
                    }
                    let childDirURL = originals.appending(path: name, directoryHint: .isDirectory)
                    if !hasPreservedMarker, regularNames.count == 1, let singleName = regularNames.first,
                       Self.isOriginalCandidate(name: singleName) {
                        var fileStat = stat()
                        let size: Int64 = fstatat(childFD, singleName, &fileStat, 0) == 0 ? fileStat.st_size : 0
                        resolved.append((id, childDirURL.appending(path: singleName), size))
                    } else if hasPreservedMarker || !regularNames.isEmpty {
                        let files = Self.originalFiles(in: childDirURL)
                        if files.count == 1, let file = files.first, Self.isOriginalCandidate(name: file.lastPathComponent) {
                            resolved.append((id, file, Self.bytes(file)))
                        } else if !files.isEmpty {
                            needsName.append((id, files))
                        }
                    }
                } else if isReg {
                    let stem = name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name
                    guard let id = UUID(uuidString: stem) else { continue }
                    if !hasStat {
                        _ = fstatat(rootFD, name, &entryStat, 0)
                    }
                    resolved.append((id, originals.appending(path: name), entryStat.st_size))
                }
            }
        }
        return (resolved, needsName)
    }

    private func resolveOriginalEntries(
        _ entries: [(id: UUID, files: [URL])], expectedNames: [UUID: String] = [:]
    ) -> [OriginalEntry] {
        entries.compactMap { id, files in
            guard let file = Self.resolveOriginal(from: files, expectedName: expectedNames[id]) else { return nil }
            return (id, file, Self.bytes(file))
        }
    }

    func originalEntries() -> [(id: UUID, url: URL, bytes: Int64)] {
        let scan = scanOriginalEntries()
        return scan.resolved + resolveOriginalEntries(scan.needsName)
    }

    func originalEntries(in database: LibraryDatabase) async throws -> [(id: UUID, url: URL, bytes: Int64)] {
        let scan = scanOriginalEntries()
        guard !scan.needsName.isEmpty else { return scan.resolved }
        let assets = try await database.assets(ids: scan.needsName.map(\.id))
        let expectedNames = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, Self.storageFileName(for: $0.fileName)) })
        return scan.resolved + resolveOriginalEntries(scan.needsName, expectedNames: expectedNames)
    }

    private static func bytes(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

nonisolated struct MediaRender: Sendable {
    let poster: CGImage
    let width: Int
    let height: Int
    let duration: Double?
    let text: String?

    init(_ poster: CGImage, width: Int? = nil, height: Int? = nil, duration: Double? = nil, text: String? = nil) {
        self.poster = poster
        self.width = width ?? poster.width
        self.height = height ?? poster.height
        self.duration = duration.flatMap { $0.isFinite ? $0 : nil }
        self.text = text
    }
}
