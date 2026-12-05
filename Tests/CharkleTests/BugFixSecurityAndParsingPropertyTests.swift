@testable import CharkleCanvas
@testable import CharkleCore
import Foundation
import Testing

@Suite("Bug-Fix Property Tests — Security, Network, Framing & Parsing")
struct BugFixSecurityAndParsingPropertyTests {

    // MARK: - 1. SSRF Guards (WebBookmark + VideoNetworkSafety)

    @Test("Property: WebBookmark & VideoNetworkSafety block all private, loopback, link-local, CGNAT, and IPv4-mapped IPv6 targets")
    func ssrfGuardsBlockAllNonPublicAddresses() throws {
        try PropertyRunner.check("SSRF non-public host rejection", iterations: 200, seed: 0x55EF_0001) { rng, iter in
            let o1 = rng.nextInt(in: 0...255)
            let o2 = rng.nextInt(in: 0...255)
            let o3 = rng.nextInt(in: 0...255)
            let o4 = rng.nextInt(in: 0...255)
            let port = rng.nextInt(in: 1...65535)
            let path = "/" + rng.nextASCIIString(lengthRange: 0...16)
            let scheme = rng.pick(["http", "https"])

            let privateHosts: [String] = [
                "127.\(o2).\(o3).\(o4)",
                "10.\(o2).\(o3).\(o4)",
                "172.\(rng.nextInt(in: 16...31)).\(o3).\(o4)",
                "192.168.\(o3).\(o4)",
                "169.254.\(o3).\(o4)",
                "0.\(o2).\(o3).\(o4)",
                "[::1]",
                "[::ffff:127.\(o2).\(o3).\(o4)]",
                "[::ffff:10.\(o2).\(o3).\(o4)]",
                "[::ffff:192.168.\(o3).\(o4)]",
                "[fe80::\(String(o1, radix: 16)):\(String(o2, radix: 16))]",
                "[fc00::\(String(o3, radix: 16)):\(String(o4, radix: 16))]",
                "[fd12::\(String(o3, radix: 16)):\(String(o4, radix: 16))]",
                "localhost",
                "localhost.",
                "\(rng.nextASCIIString(lengthRange: 1...8)).localhost",
                "\(rng.nextASCIIString(lengthRange: 1...8)).localhost.",
                "\(rng.nextASCIIString(lengthRange: 1...8)).local",
                "\(rng.nextASCIIString(lengthRange: 1...8)).local.",
                "metadata.google.internal.",
                "intranet"
            ]
            let host = rng.pick(privateHosts)
            let rawURL = "\(scheme)://\(host):\(port)\(path)"
            let url = try #require(URL(string: rawURL), "Invalid generated URL: \(rawURL) iter=\(iter)")

            #expect(!WebBookmark.isSafeRemoteFetchURL(url), "WebBookmark SSRF allowed \(rawURL) (iter=\(iter))")
            #expect(!VideoNetworkSafety.isAllowedPublicURL(url), "VideoNetworkSafety allowed \(rawURL) (iter=\(iter))")

            // CGNAT 100.64.0.0/10 is also non-public in VideoNetworkSafety
            let cgnatIP = "100.\(rng.nextInt(in: 64...127)).\(o3).\(o4)"
            #expect(!VideoNetworkSafety.isPublicIPAddress(cgnatIP), "CGNAT IP \(cgnatIP) must be non-public")
        }
    }

    @Test("Property: VideoNetworkSafety blocks all HTTPS->HTTP downgrades and strips Cookie/Authorization on every cross-host redirect")
    func videoRedirectSecurityInvariant() throws {
        let hosts = ["api.bilibili.com", "upos-sz-mirror.bilivideo.com", "www.youtube.com", "rr1.googlevideo.com", "cdn.example.org"]
        try PropertyRunner.check("Redirect security", iterations: 150, seed: 0x55EF_0002) { rng, iter in
            let origHost = rng.pick(hosts)
            let nextHost = rng.pick(hosts)
            let cookieVal = "SESSDATA=" + rng.nextASCIIString(lengthRange: 8...24)
            let authVal = "Bearer " + rng.nextASCIIString(lengthRange: 8...24)

            var orig = URLRequest(url: try #require(URL(string: "https://\(origHost)/\(rng.nextASCIIString(lengthRange: 1...12))")))
            orig.setValue(cookieVal, forHTTPHeaderField: "Cookie")
            orig.setValue(authVal, forHTTPHeaderField: "Authorization")

            // 1. HTTPS -> HTTP downgrade MUST ALWAYS be blocked
            let downgrade = URLRequest(url: try #require(URL(string: "http://\(nextHost)/\(rng.nextASCIIString(lengthRange: 1...12))")))
            #expect(
                VideoNetworkSafety.sanitizedRedirectRequest(originalRequest: orig, proposedRequest: downgrade, validateDNS: false) == nil,
                "Downgrade allowed for \(origHost) -> \(nextHost) (iter=\(iter))"
            )

            // 2. HTTPS -> HTTPS redirect: cross-host strips Cookie & Authorization; same-host preserves
            var proposed = URLRequest(url: try #require(URL(string: "https://\(nextHost)/\(rng.nextASCIIString(lengthRange: 1...12))")))
            proposed.setValue(cookieVal, forHTTPHeaderField: "Cookie")
            proposed.setValue(authVal, forHTTPHeaderField: "Authorization")
            let sanitized = try #require(
                VideoNetworkSafety.sanitizedRedirectRequest(originalRequest: orig, proposedRequest: proposed, validateDNS: false),
                "Valid HTTPS redirect rejected (iter=\(iter))"
            )
            if origHost != nextHost {
                #expect(sanitized.value(forHTTPHeaderField: "Cookie") == nil, "Cross-host Cookie leaked (iter=\(iter))")
                #expect(sanitized.value(forHTTPHeaderField: "Authorization") == nil, "Cross-host Auth leaked (iter=\(iter))")
            } else {
                #expect(sanitized.value(forHTTPHeaderField: "Cookie") == cookieVal)
            }
        }
    }

    // MARK: - 2. MCPStdioFrameParser Chunk-Split & Oversized Drain Recovery

    @Test("Property: MCPStdioFrameParser is invariant to arbitrary byte chunking and always recovers after oversized frames")
    func mcpStdioFrameParserChunkInvarianceAndRecovery() {
        PropertyRunner.check("MCP framing chunk invariance", iterations: 120, seed: 0x0CF0_0003) { rng, iter in
            let maxBytes = 1024
            var parser = MCPStdioFrameParser(maxFrameBytes: maxBytes)

            // Build a stream mixing Content-Length (CRLF & LF), NDJSON, and oversized Content-Length frames
            var wire = Data()
            var expectedMessages: [Data] = []
            var expectedInvalidCount = 0

            let frameCount = rng.nextInt(in: 2...8)
            for idx in 0..<frameCount {
                let kind = rng.nextInt(in: 0...3)
                switch kind {
                case 0, 1:
                    // Valid Content-Length frame (standard CRLF or mixed LF+CRLF multi-header)
                    let payloadStr = #"{"jsonrpc":"2.0","id":\#(idx),"method":"ping","tag":"\#(rng.nextASCIIString(lengthRange: 0...40))"}"#
                    let payload = Data(payloadStr.utf8)
                    let header = kind == 0
                        ? "Content-Length: \(payload.count)\r\n\r\n"
                        : "Content-Type: application/json\nContent-Length: \(payload.count)\r\n\r\n"
                    wire.append(Data(header.utf8))
                    wire.append(payload)
                    expectedMessages.append(payload)
                case 2:
                    // Valid NDJSON frame
                    let payloadStr = #"{"jsonrpc":"2.0","id":\#(idx),"method":"tools/list","x":"\#(rng.nextASCIIString(lengthRange: 0...30))"}"#
                    let payload = Data(payloadStr.utf8)
                    wire.append(payload)
                    wire.append(0x0A)
                    expectedMessages.append(payload)
                default:
                    // Oversized Content-Length frame that MUST be drained cleanly without poisoning the next frame
                    let bigLen = rng.nextInt(in: (maxBytes + 1)...(maxBytes + 600))
                    wire.append(Data("Content-Length: \(bigLen)\r\n\r\n".utf8))
                    wire.append(Data(repeating: 0x7B, count: bigLen)) // '{' bytes that must NOT be parsed as NDJSON
                    expectedInvalidCount += 1
                }
            }

            // Feed the wire stream in random chunk sizes (including 1-byte torture chunks)
            var actualMessages: [Data] = []
            var actualInvalidCount = 0
            var offset = 0
            while offset < wire.count {
                let step = rng.nextBool(probability: 0.25) ? 1 : rng.nextInt(in: 1...max(1, min(64, wire.count - offset)))
                let end = min(wire.count, offset + step)
                let chunk = Data(wire[offset..<end])
                offset = end
                for event in parser.append(chunk) {
                    switch event {
                    case .message(let payload, _):
                        actualMessages.append(payload)
                    case .invalidFrame:
                        actualInvalidCount += 1
                    }
                }
            }

            #expect(actualMessages == expectedMessages, "Recovered messages mismatch on iter=\(iter)")
            #expect(actualInvalidCount == expectedInvalidCount, "Invalid frame count mismatch on iter=\(iter)")
        }
    }

    // MARK: - 3. VideoAuthCookieCodec Injection & Domain Allowlist

    @Test("Property: VideoAuthCookieCodec strips all control/injection characters and blocks spoofed lookalike domains")
    func videoAuthCookieSanitizationAndAllowlist() {
        let injectionChars: [Character] = ["\r", "\n", "\t", "\0", "\u{0B}", "\u{0C}"]
        PropertyRunner.check("Cookie sanitization & domain allowlist", iterations: 160, seed: 0xC00E_0004) { rng, iter in
            var dirty = rng.nextASCIIString(lengthRange: 1...20)
            for _ in 0..<rng.nextInt(in: 1...6) {
                let idx = dirty.index(dirty.startIndex, offsetBy: rng.nextInt(in: 0...dirty.count))
                dirty.insert(rng.pick(injectionChars), at: idx)
            }
            let sanitized = VideoAuthCookieCodec.sanitizeToken(dirty)
            #expect(!sanitized.contains("\r") && !sanitized.contains("\n") && !sanitized.contains("\t") && !sanitized.contains("\0"),
                    "Injection char survived sanitization on iter=\(iter)")
            #expect(VideoAuthCookieCodec.sanitizeToken(sanitized) == sanitized, "Sanitization must be idempotent")

            // Lookalike spoof domains must never pass bilibili/youtube/douyin allowlists
            let prefix = rng.nextASCIIString(lengthRange: 1...6)
            let spoofedDomains = [
                "\(prefix)bilibili.com",
                "bilibili.com.\(prefix).evil.com",
                "\(prefix)youtube.com",
                "youtube.com.\(prefix).net",
                "\(prefix)douyin.com",
                "douyin.com.\(prefix).org"
            ]
            let spoofEntries = spoofedDomains.map {
                VideoCookieEntry(domain: $0, name: "SESSDATA", value: "spoof")
            }
            for platform in [VideoAuthPlatform.bilibili, .youtube, .douyin] {
                let kept = VideoAuthCookieCodec.filterCookies(spoofEntries, for: platform)
                #expect(kept.isEmpty, "Spoofed domain leaked for \(platform) on iter=\(iter): \(kept.map(\.domain))")
            }
        }
    }

    // MARK: - 4. Filename Sanitization & Extension Preservation

    @Test("Property: MediaPipeline.cleanFileName bounds length, preserves valid extensions, and eliminates path traversal")
    func cleanFileNameInvariants() {
        let exts = ["png", "jpg", "webp", "pdf", "docx", "mp4", "pur", "heic"]
        PropertyRunner.check("cleanFileName safety", iterations: 200, seed: 0xF11E_0005) { rng, iter in
            let ext = rng.pick(exts)
            let rawStem = iter == 0
                ? String(repeating: "a", count: 135) + " " + String(repeating: "b", count: 10)
                : rng.nextUnicodeString(lengthRange: 1...260)
            let raw = rawStem + "." + ext
            let cleaned = MediaPipeline.cleanFileName(raw)

            #expect(!cleaned.isEmpty, "Cleaned filename empty on iter=\(iter)")
            #expect(cleaned.count <= 140, "Cleaned filename exceeded 140 chars (\(cleaned.count)) on iter=\(iter)")
            #expect(!cleaned.contains("/"), "Slash leaked in filename on iter=\(iter): \(cleaned)")
            #expect(!cleaned.contains("\0"), "NUL leaked in filename on iter=\(iter)")
            #expect(cleaned.lowercased().hasSuffix(".\(ext)"), "Extension .\(ext) lost on iter=\(iter): \(cleaned)")
            #expect(MediaPipeline.cleanFileName(cleaned) == cleaned, "cleanFileName not idempotent on iter=\(iter): \(cleaned)")
        }
    }

    // MARK: - 5. UTF-8 Multi-Byte Prefix Truncation Safety

    @Test("Property: CanvasFormatters.decodeUTF8Prefix never produces U+FFFD, never exceeds maxBytes, and is always a valid prefix")
    func decodeUTF8PrefixSafety() {
        PropertyRunner.check("decodeUTF8Prefix multi-byte safety", iterations: 200, seed: 0x07F8_0006) { rng, iter in
            let text = rng.nextUnicodeString(lengthRange: 1...80)
            let data = Data(text.utf8)
            let budget = rng.nextInt(in: 0...(data.count + 8))

            let decoded = CanvasFormatters.decodeUTF8Prefix(data, maxBytes: budget)
            let decodedData = Data(decoded.utf8)
            #expect(decodedData.count <= budget, "UTF-8 byte count \(decodedData.count) > budget \(budget) (iter=\(iter))")
            #expect(!decoded.contains("\u{FFFD}"), "Replacement char U+FFFD emitted on iter=\(iter)")
            #expect(data.starts(with: decodedData), "Decoded UTF-8 bytes are not a prefix of original bytes (iter=\(iter))")
            if budget >= data.count {
                #expect(decoded == text, "Full budget should recover full text (iter=\(iter))")
            }
        }
    }

    // MARK: - 6. Numeric Parsers & Canonical URL Builders

    @Test("Property: Chinese metric parser, exposure formatter, and X/GitHub URL builders resist adversarial inputs without trapping")
    func numericParsersAndURLBuildersResistAdversarialInputs() {
        let units = ["", "k", "K", "w", "W", "万", "亿", "m", "M"]
        PropertyRunner.check("Numeric & URL parser safety", iterations: 200, seed: 0x0A00_0007) { rng, iter in
            // 1. Exposure time never crashes on NaN / Inf / subnormal / negative / huge doubles
            let val = rng.nextAdversarialDouble()
            let formatted = ImageMetadataExtractor.formatExposureTime(val)
            if !val.isFinite || val <= 0 {
                #expect(formatted == nil, "Non-positive/non-finite exposure \(val) formatted as \(String(describing: formatted))")
            }

            // 2. Chinese metric parser rejects non-finite / overflow / unit-negative tokens and never returns negative Int
            let badPrefix = rng.pick(["inf", "-inf", "nan", "NaN", "-5", "-0.1", "1e30", "1e309", "abc", ""])
            let unit = rng.pick(units)
            let parsedBad = XiaohongshuPostResolver.parseChineseMetricCount(badPrefix + unit)
            if let value = parsedBad {
                #expect(value >= 0, "Negative metric count returned for '\(badPrefix + unit)' on iter=\(iter)")
                #expect(badPrefix == "-5" && unit.isEmpty, "Unexpected parse of malformed metric '\(badPrefix + unit)' -> \(value) on iter=\(iter)")
            }

            // 3. Valid non-negative finite metric parses to non-negative Int
            let goodNum = rng.nextDouble(in: 0.1...999.9)
            let goodStr = String(format: "%.1f", goodNum) + rng.pick(["", "k", "万"])
            if let parsed = XiaohongshuPostResolver.parseChineseMetricCount(goodStr) {
                #expect(parsed >= 0)
            }

            // 4. GitHub & X canonicalURL builders never crash on arbitrary strings with spaces/unicode
            let dirtyA = rng.nextUnicodeString(lengthRange: 0...30)
            let dirtyB = rng.nextUnicodeString(lengthRange: 0...30)
            let gh = GitHubRepoReference(owner: dirtyA, repo: dirtyB).canonicalURL
            #expect(gh.host() == "github.com")
            let x = XPostReference(handle: dirtyA, tweetID: dirtyB).canonicalURL
            #expect(x.host() == "x.com")
        }
    }

    // MARK: - 7. SmartDeduplicator Canonical Bookmark Key

    @Test("Property: SmartDeduplicator.canonicalBookmarkKey strips utm_* tracking params while preserving ?s= and ?t= on generic sites")
    func smartDeduplicatorCanonicalBookmarkInvariants() {
        PropertyRunner.check("Canonical bookmark key", iterations: 160, seed: 0xDED0_0008) { rng, iter in
            let slug = rng.nextASCIIString(lengthRange: 3...12)
            let sValA = rng.nextASCIIString(lengthRange: 2...8)
            let sValB = sValA + "x"
            let tVal = rng.nextInt(in: 1...999)
            let utmSource = rng.nextASCIIString(lengthRange: 2...8)
            let utmCampaign = rng.nextASCIIString(lengthRange: 2...8)

            // Generic site: ?s= and ?t= MUST distinguish distinct pages
            let genericA = AssetRecord(title: "A", fileName: "a.webloc", mediaKind: .webBookmark,
                                       sourceURL: "https://example.com/\(slug)?s=\(sValA)&t=\(tVal)")
            let genericB = AssetRecord(title: "B", fileName: "b.webloc", mediaKind: .webBookmark,
                                       sourceURL: "https://example.com/\(slug)?s=\(sValB)&t=\(tVal)")
            let keyA = SmartDeduplicator.canonicalBookmarkKey(for: genericA)
            let keyB = SmartDeduplicator.canonicalBookmarkKey(for: genericB)
            #expect(keyA != nil && keyB != nil && keyA != keyB, "Generic ?s= collapsed on iter=\(iter)")

            // Adding utm_* params MUST NOT change the canonical key
            let withUTM = AssetRecord(title: "UTM", fileName: "u.webloc", mediaKind: .webBookmark,
                                      sourceURL: "https://example.com/\(slug)?utm_source=\(utmSource)&s=\(sValA)&t=\(tVal)&utm_campaign=\(utmCampaign)")
            #expect(SmartDeduplicator.canonicalBookmarkKey(for: withUTM) == keyA, "utm_* changed canonical key on iter=\(iter)")
        }
    }

    // MARK: - 8. LLM <think> Stripping & Balanced JSON Extraction

    @Test("Property: MoodboardAgentHarness.extractJSONObject and AIHTTPClient.caption ignore arbitrary <think> blocks with nested braces")
    func llmThinkStrippingAndBalancedJSON() throws {
        try PropertyRunner.check("LLM <think> + balanced JSON extraction", iterations: 120, seed: 0xA100_0009) { rng, iter in
            let title = rng.nextASCIIString(lengthRange: 3...24)
            let count = rng.nextInt(in: 1...50)
            let noiseBraces = String(repeating: "{", count: rng.nextInt(in: 1...5))
                + #"{"fake": true, "title": "WRONG"}"#
                + String(repeating: "}", count: rng.nextInt(in: 0...4))
            let preamble = rng.pick(["Here is the plan:", "Result {meta: ok}:", "```json\n", ""])
            let suffix = preamble.contains("```") ? "\n```" : ""

            let raw = "<think>\(noiseBraces)</think>\n\(preamble)\n{\"title\": \"\(title)\", \"count\": \(count)}\(suffix)"
            let extracted = try MoodboardAgentHarness.extractJSONObject(from: raw)
            #expect(extracted["title"] as? String == title, "Wrong title extracted on iter=\(iter)")
            #expect(extracted["count"] as? Int == count, "Wrong count extracted on iter=\(iter)")

            let captionRaw = "<think>{\"description\": \"WRONG\"} \(noiseBraces)</think>\n{\"description\": \"\(title)\"}"
            let caption = try AIHTTPClient.caption(captionRaw)
            #expect(caption.description == title, "Wrong caption extracted on iter=\(iter)")
        }
    }

    // MARK: - 9. Markdown Deep Nesting & Unclosed Tag Resilience

    @Test("Property: MarkdownDocumentParser terminates safely on deep <details> nesting and unclosed HTML blocks")
    func markdownDeepNestingAndUnclosedTagResilience() {
        PropertyRunner.check("Markdown deep nesting safety", iterations: 60, seed: 0x0A8D_000A) { rng, iter in
            let depth = rng.nextInt(in: 15...60)
            let heading = "Heading_" + rng.nextASCIIString(lengthRange: 3...12)
            let body = rng.nextASCIIString(lengthRange: 4...24)

            let deep = String(repeating: "<details><summary>L</summary>\n", count: depth)
                + body
                + String(repeating: "\n</details>", count: rng.nextInt(in: 0...depth))
            let blocks = MarkdownDocumentParser.parse(deep)
            #expect(!blocks.isEmpty, "Deep details produced empty blocks on iter=\(iter)")

            let unclosedTag = rng.pick(["<p>", "<div>", "<section>"])
            let unclosed = "\(unclosedTag)Unclosed \(body)\n\n# \(heading)\n"
            let recovered = MarkdownDocumentParser.parse(unclosed)
            let foundHeading = recovered.contains { block in
                if case .heading(_, _, let text, _) = block {
                    return text.contains(heading)
                }
                return false
            }
            #expect(foundHeading, "Failed to recover heading after unclosed \(unclosedTag) on iter=\(iter)")
        }
    }

    // MARK: - 10. PureRefCodec Malformed High-Bit UInt64 Fuzz Resistance

    @Test("Property: PureRefCodec.decode never traps on arbitrary malformed or high-bit UInt64 .pur payloads")
    func pureRefCodecFuzzSafety() {
        PropertyRunner.check("PureRef malformed decode safety", iterations: 150, seed: 0x908E_000B) { rng, _ in
            var payload = Data("PRSF".utf8)
            let len = rng.nextInt(in: 0...128)
            for _ in 0..<len {
                // Bias heavily toward 0xFF/0x80 high-bit bytes that previously triggered Int(UInt64) traps
                if rng.nextBool(probability: 0.45) {
                    payload.append(rng.pick([0xFF, 0xFE, 0x80, 0x7F, 0x00]))
                } else {
                    payload.append(UInt8(truncatingIfNeeded: rng.next()))
                }
            }
            // Must either decode safely or throw cleanly — never trap
            _ = try? PureRefCodec.decode(data: payload)
        }
    }

    // MARK: - 11. ZipArchiveWriter / ZipArchiveReader Round-Trip & Path Traversal Guard

    @Test("Property: ZipArchiveWriter rejects all path-traversal names and round-trips arbitrary clean relative entries byte-for-byte")
    func zipArchiveTraversalAndRoundTrip() throws {
        try PropertyRunner.check("ZipArchive safety & round-trip", iterations: 80, seed: 0x2190_000C) { rng, iter in
            // 1. Path traversal / absolute paths MUST always throw ZipArchiveError
            let badName = rng.pick([
                "../" + rng.nextASCIIString(lengthRange: 1...8) + ".txt",
                "a/../../" + rng.nextASCIIString(lengthRange: 1...8),
                "/" + rng.nextASCIIString(lengthRange: 1...10),
                "dir\\..\\escape.txt"
            ])
            #expect(throws: ZipArchiveError.self) {
                var badWriter = ZipArchiveWriter()
                try badWriter.addEntry(name: badName, data: Data("x".utf8))
            }

            // 2. Clean relative paths round-trip losslessly (compressed & stored)
            var writer = ZipArchiveWriter()
            var expected: [String: Data] = [:]
            let entryCount = rng.nextInt(in: 1...6)
            for idx in 0..<entryCount {
                let name = "dir\(idx)/" + rng.nextASCIIString(lengthRange: 2...10) + ".bin"
                let byteCount = rng.nextInt(in: 0...512)
                var bytes = Data(capacity: byteCount)
                for _ in 0..<byteCount {
                    bytes.append(UInt8(truncatingIfNeeded: rng.next()))
                }
                let compress = rng.nextBool()
                try writer.addEntry(name: name, data: bytes, compress: compress)
                expected[name] = bytes
            }

            let archive = try writer.finalize()
            let reader = try ZipArchiveReader(data: archive)
            #expect(reader.entries.count == expected.count, "Entry count mismatch on iter=\(iter)")
            for (name, bytes) in expected {
                #expect(try reader.readEntry(name) == bytes, "Payload mismatch for \(name) on iter=\(iter)")
            }
        }
    }

    // MARK: - 12. VideoClipAnnotation Validation & Hex Normalization

    @Test("Property: VideoClipAnnotation.validated enforces strict time bounds, non-empty text, and canonical uppercase #RRGGBB")
    func videoClipAnnotationValidationProperty() throws {
        let hexDigits = Array("0123456789abcdefABCDEF")
        try PropertyRunner.check("VideoClipAnnotation validation", iterations: 160, seed: 0xC119_000D) { rng, iter in
            // 1. Valid inputs always succeed and normalize
            let start = rng.nextDouble(in: 0...3600)
            let end = start + rng.nextDouble(in: 0.05...600)
            let coreTitle = rng.nextASCIIString(lengthRange: 1...20)
            let paddedTitle = "  " + coreTitle + "  "
            let rawHex = "#" + String((0..<6).map { _ in rng.pick(hexDigits) })

            let (valid, uuid) = try VideoClipAnnotation.validated(
                from: VideoClipAnnotationInput(
                    startSeconds: start,
                    endSeconds: end,
                    title: paddedTitle,
                    note: "  note  ",
                    colorHex: rawHex
                ),
                hasThumbnail: rng.nextBool()
            )
            #expect(valid.id == uuid.uuidString.uppercased(), "UUID not uppercased on iter=\(iter)")
            #expect(valid.title == coreTitle)
            #expect(valid.colorHex == rawHex.uppercased())
            #expect(valid.endSeconds > valid.startSeconds && valid.startSeconds >= 0)

            // 2. Inverted or negative bounds always throw
            let badStart = rng.nextBool() ? -rng.nextDouble(in: 0.01...100) : end
            let badEnd = badStart < 0 ? rng.nextDouble(in: 1...10) : start
            #expect(throws: Error.self) {
                _ = try VideoClipAnnotation.validated(
                    from: VideoClipAnnotationInput(startSeconds: badStart, endSeconds: badEnd, title: "Valid"),
                    hasThumbnail: false
                )
            }

            // 3. Whitespace-only title+note always throws
            let spaces = String(repeating: " ", count: rng.nextInt(in: 0...6))
            #expect(throws: Error.self) {
                _ = try VideoClipAnnotation.validated(
                    from: VideoClipAnnotationInput(startSeconds: 1, endSeconds: 5, title: spaces, note: spaces),
                    hasThumbnail: false
                )
            }
        }
    }
}
