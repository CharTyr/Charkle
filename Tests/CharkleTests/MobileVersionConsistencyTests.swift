import Foundation
import Testing

@Suite("iOS version numbers stay in sync")
struct MobileVersionConsistencyTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func readSource(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appending(path: relativePath), encoding: .utf8)
    }

    private func plistValue(_ key: String, in relativePath: String) throws -> String? {
        let data = try Data(contentsOf: Self.repoRoot.appending(path: relativePath))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return plist?[key] as? String
    }

    private func settingValues(_ key: String, in project: String) -> Set<String> {
        var values = Set<String>()
        for line in project.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\(key) = ") else { continue }
            values.insert(String(trimmed.dropFirst(key.count + 3).dropLast()))
        }
        return values
    }

    @Test("Project settings, both Info.plists and the settings fallback agree")
    func versionsAgree() throws {
        let project = try readSource("ios/CharkleMobile.xcodeproj/project.pbxproj")
        let marketing = settingValues("MARKETING_VERSION", in: project)
        let build = settingValues("CURRENT_PROJECT_VERSION", in: project)
        #expect(marketing.count == 1)
        #expect(build.count == 1)
        let version = try #require(marketing.first)
        let buildNumber = try #require(build.first)

        for plist in ["ios/CharkleMobile/Info.plist", "ios/CharkleShareExtension/Info.plist"] {
            #expect(try plistValue("CFBundleShortVersionString", in: plist) == version)
            #expect(try plistValue("CFBundleVersion", in: plist) == buildNumber)
        }

        let settings = try readSource("ios/CharkleMobile/Views/MobileSettingsView.swift")
        #expect(settings.contains("as? String ?? \"\(version)\""))
        #expect(settings.contains("as? String ?? \"\(buildNumber)\""))

        let readme = try readSource("ios/README.md")
        #expect(readme.hasPrefix("# Charkle for iPadOS & iOS (`v\(version)`)"))
    }
}
