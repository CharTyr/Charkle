import CharkleCore
import Foundation
import Testing

@Suite("Manual Asset Tag Autocomplete Tests")
struct TagAutocompleteTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CharkleTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func readSource(_ relativePath: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private let sampleLibraryTags: [TagCount] = [
        TagCount(name: "建筑", count: 42),
        TagCount(name: "建筑设计", count: 18),
        TagCount(name: "光影", count: 35),
        TagCount(name: "自然光影", count: 12),
        TagCount(name: "UI", count: 29),
        TagCount(name: "UI设计", count: 16),
        TagCount(name: "Cyberpunk", count: 9),
        TagCount(name: "极简主义", count: 14),
        TagCount(name: "材质", count: 22),
    ]

    @Test("Exact, prefix, substring, full pinyin, and pinyin initials rank in strict priority order")
    func rankingAndPinyinMatching() {
        let exactAndPrefix = TagAutocomplete.suggest(
            input: "建筑",
            libraryTags: sampleLibraryTags
        )
        #expect(exactAndPrefix.options.map(\.name) == ["建筑", "建筑设计"])
        // Exact match exists -> no redundant createNew option
        #expect(!exactAndPrefix.options.contains { if case .createNew = $0.kind { return true }; return false })

        let fullPinyin = TagAutocomplete.suggest(
            input: "jianzhu",
            libraryTags: sampleLibraryTags
        )
        #expect(fullPinyin.options.prefix(2).map(\.name) == ["建筑", "建筑设计"])
        #expect(fullPinyin.options.last?.kind == .createNew)
        #expect(fullPinyin.options.last?.name == "jianzhu")

        let initials = TagAutocomplete.suggest(
            input: "gy",
            libraryTags: sampleLibraryTags
        )
        #expect(initials.options.prefix(2).map(\.name) == ["光影", "自然光影"])

        let multiTerm = TagAutocomplete.suggest(
            input: "建 设",
            libraryTags: sampleLibraryTags
        )
        #expect(multiTerm.options.first?.name == "建筑设计")
    }

    @Test("Comma and Chinese-comma drafts autocomplete only the trailing token and exclude already typed prefixes")
    func multiTagCommaParsing() {
        let parsed = TagAutocomplete.parseInput("光影, #建")
        #expect(parsed.committedPrefixTags == ["光影"])
        #expect(parsed.activeToken == "建")
        #expect(parsed.hasTrailingSeparator == true)

        let cnComma = TagAutocomplete.suggest(
            input: "建筑，光",
            libraryTags: sampleLibraryTags
        )
        #expect(cnComma.committedPrefixTags == ["建筑"])
        #expect(cnComma.activeToken == "光")
        #expect(cnComma.options.first?.name == "光影")
        #expect(!cnComma.options.contains(where: { $0.name == "建筑" }))

        let committed = TagAutocomplete.commitTags(
            selecting: cnComma.options.first,
            rawInput: "建筑，光",
            libraryTags: sampleLibraryTags
        )
        #expect(committed == ["建筑", "光影"])

        if let first = cnComma.options.first {
            let tabbed = TagAutocomplete.tabCompletedInput(selecting: first, rawInput: "建筑，光")
            #expect(tabbed == "建筑, 光影")
        }
    }

    @Test("Already-applied tags are excluded without offering duplicate creation, while longer matches stay selectable")
    func alreadyAppliedExclusionAndLongerMatches() {
        let result = TagAutocomplete.suggest(
            input: "建筑",
            libraryTags: sampleLibraryTags,
            excludedTags: ["建筑"]
        )
        #expect(result.alreadyAppliedExactMatch == "建筑")
        #expect(result.options.map(\.name) == ["建筑设计"])
        #expect(!result.options.contains { if case .createNew = $0.kind { return true }; return false })
    }

    @Test("Empty query prioritizes recently touched tags followed by high-count library tags")
    func emptyQueryRecentAndPopularRanking() {
        let result = TagAutocomplete.suggest(
            input: "",
            libraryTags: sampleLibraryTags,
            recentTagNames: ["材质", "Cyberpunk"],
            tagUsageFrequency: ["材质": 8, "cyberpunk": 3],
            excludedTags: ["建筑"],
            emptyQueryLimit: 4
        )
        #expect(result.isEmptyQuery)
        #expect(result.options.count == 4)
        #expect(result.options[0].name == "材质")
        #expect(result.options[1].name == "Cyberpunk")
        #expect(!result.options.contains(where: { $0.name == "建筑" }))
    }

    @Test("AI suggested tags integrate into suggestions even when not yet in library")
    func aiSuggestedTagIntegration() {
        let result = TagAutocomplete.suggest(
            input: "赛博",
            libraryTags: sampleLibraryTags,
            suggestedAssetTags: ["赛博废土"]
        )
        #expect(result.options.first?.name == "赛博废土")
        #expect(result.options.first?.kind == .existing(count: 0, isAISuggested: true))
    }

    @Test("Commit canonicalizes case-insensitive exact library matches and highlights matched substring ranges")
    func canonicalizationAndHighlightRanges() {
        let committed = TagAutocomplete.commitTags(
            selecting: nil,
            rawInput: "#ui, cyberpunk",
            libraryTags: sampleLibraryTags
        )
        #expect(committed == ["UI", "Cyberpunk"])

        let range = TagAutocomplete.matchedRange(in: "自然光影", for: "光影")
        #expect(range != nil)
        if let range {
            #expect(String("自然光影"[range]) == "光影")
        }
    }

    @Test("Batch selection excludes only tags present on every asset and unions AI suggestions")
    func batchContextIntersectionAndUnion() {
        let a = AssetRecord(title: "A", fileName: "a.jpg", tags: ["建筑", "光影"], suggestedTags: ["极简", "现代"])
        let b = AssetRecord(title: "B", fileName: "b.jpg", tags: ["建筑", "材质"], suggestedTags: ["现代", "混凝土"])

        let ctx = TagAutocomplete.batchContext(for: [a, b])
        #expect(ctx.excludedTags == ["建筑"])
        #expect(ctx.suggestedTags == ["极简", "现代", "混凝土"])

        let result = TagAutocomplete.suggest(
            input: "光",
            libraryTags: sampleLibraryTags,
            suggestedAssetTags: ctx.suggestedTags,
            excludedTags: ctx.excludedTags
        )
        // "光影" is only on asset A, so it must remain selectable to apply to asset B
        #expect(result.options.first?.name == "光影")
    }

    @Test("CharkleTagAutocompleteField guards IME composition and is wired across all manual asset tag surfaces")
    func uiWiringAndIMESafetyContract() throws {
        let component = try readSource("Sources/CharkleApp/DesignSystem/CharkleTagAutocompleteField.swift")
        #expect(component.contains("hasMarkedText()"))
        #expect(component.contains("CharkleTagAutocompleteEventBridge"))
        #expect(component.contains("makeFirstResponder(nil)"))
        #expect(component.contains(".leftMouseDown"))
        #expect(component.contains("case 53:"))
        #expect(component.contains(".onKeyPress(.downArrow)"))
        #expect(component.contains(".onKeyPress(.upArrow)"))
        #expect(component.contains(".onKeyPress(.tab)"))
        #expect(component.contains(".onKeyPress(.escape)"))
        #expect(component.contains("CharkleMotion.accessible"))

        let inspector = try readSource("Sources/CharkleApp/Views/InspectorView.swift")
        #expect(inspector.components(separatedBy: "CharkleTagAutocompleteField(").count - 1 >= 2)

        let mainWindow = try readSource("Sources/CharkleApp/Views/MainWindowView.swift")
        #expect(mainWindow.contains("CharkleTagAutocompleteField("))

        let smartFolder = try readSource("Sources/CharkleApp/Views/SmartFolderEditorSheet.swift")
        #expect(smartFolder.contains("CharkleTagAutocompleteField("))
    }
}
