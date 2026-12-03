import Foundation
import Testing
@testable import CharkleCore

/// Test-only fixture that populates a `LiveCharkleEngine` with >= 10 distinct assets,
/// >= 4 folders (including `Typography`), Inbox entries, and a saved moodboard for
/// storage migration tests without shipping sample-seeding code in production targets.
enum SampleLibraryFixture {
    static func populateMigrationFixture(in engine: LiveCharkleEngine) async throws {
        let folderNames = ["UI Inspiration", "Typography", "Editorial", "Architecture"]
        var folderIDsByName: [String: UUID] = [:]
        for name in folderNames {
            let created = try await engine.createFolder(name: name, parentID: nil)
            folderIDsByName[name] = created.id
        }

        let specs: [(name: String, hex: String, folderName: String?)] = [
            ("Dashboard-Study.png", "#1E2024", "UI Inspiration"),
            ("Mobile-Card.png", "#2A60E0", "UI Inspiration"),
            ("Swiss-Serif.png", "#3D5A80", "Typography"),
            ("Grid-Poster.png", "#4E7D96", "Typography"),
            ("Magazine-Spread.png", "#D4A373", "Editorial"),
            ("Print-Column.png", "#E5B243", "Editorial"),
            ("Stone-Courtyard.png", "#6B8E76", "Architecture"),
            ("Concrete-Light.png", "#5C6B73", "Architecture"),
            ("Inbox-Sketch-1.png", "#BA6B55", nil),
            ("Inbox-Sketch-2.png", "#C8B8A6", nil)
        ]

        var importedAssets: [AssetRecord] = []
        for spec in specs {
            let png = try BackendFixture.artwork(spec.hex)
            let targetFolderID = spec.folderName.flatMap { folderIDsByName[$0] }
            let created = try await engine.ingest(
                [.imageData(png, suggestedName: spec.name, sourceURL: nil)],
                targetFolderID: targetFolderID,
                targetBoardID: nil
            )
            importedAssets.append(contentsOf: created)
        }

        let boardAssets = Array(importedAssets.prefix(6))
        let board = MoodboardDocument(
            title: "Migration Reference Board",
            subtitle: "Test fixture moodboard",
            nodes: MoodboardCurator.editorialNodes(boardAssets),
            extractedPalette: MoodboardCurator.palette(boardAssets.flatMap(\.dominantColors), count: 5),
            candidateAssetIDs: importedAssets.dropFirst(6).map(\.id)
        )
        _ = try await engine.saveBoard(board)
    }
}
