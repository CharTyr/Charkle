import AppKit
import Foundation
import Testing

@Suite("Repository-Wide Mechanical Guardrail Enforcement")
struct RepoGuardrailEnforcementTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CharkleTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    @Test("All repository-wide mechanical guardrails pass (scripts/lint-guardrails.py)")
    func pythonGuardrailLinterPasses() throws {
        let scriptURL = Self.repoRoot.appendingPathComponent("scripts/lint-guardrails.py")
        #expect(FileManager.default.fileExists(atPath: scriptURL.path))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", scriptURL.path]
        process.currentDirectoryURL = Self.repoRoot

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        process.waitUntilExit()

        let outText = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errText = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(
            process.terminationStatus == 0,
            "lint-guardrails.py failed (exit \(process.terminationStatus)):\n\(outText)\n\(errText)"
        )
    }

    @Test("Every literal SF Symbol across all of Sources/CharkleApp and Sources/CharkleCanvas exists on macOS")
    func allMacOSSFSymbolLiteralsExist() throws {
        let roots = [
            Self.repoRoot.appendingPathComponent("Sources/CharkleApp", isDirectory: true),
            Self.repoRoot.appendingPathComponent("Sources/CharkleCanvas", isDirectory: true),
        ]
        let regex = try NSRegularExpression(
            pattern: #"(?:systemName|systemImage|systemSymbolName)\s*:\s*"([a-zA-Z0-9._]+)""#
        )

        var symbolsToLocations: [String: [String]] = [:]
        var scannedFiles = 0

        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                Issue.record("Failed to enumerate \(root.path)")
                continue
            }

            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                scannedFiles += 1
                let content = try String(contentsOf: fileURL, encoding: .utf8)
                let relPath = fileURL.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
                let nsRange = NSRange(content.startIndex..<content.endIndex, in: content)
                for match in regex.matches(in: content, range: nsRange) {
                    if let range = Range(match.range(at: 1), in: content) {
                        let symbol = String(content[range])
                        symbolsToLocations[symbol, default: []].append(relPath)
                    }
                }
            }
        }

        #expect(scannedFiles > 30, "Expected to scan all macOS App & Canvas Swift files")
        #expect(symbolsToLocations.count > 100, "Expected to verify >100 unique SF Symbols")

        for (symbol, locations) in symbolsToLocations.sorted(by: { $0.key < $1.key }) {
            #expect(
                NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil,
                "Nonexistent macOS SF Symbol '\(symbol)' referenced in \(locations.joined(separator: ", "))"
            )
        }
    }
}
