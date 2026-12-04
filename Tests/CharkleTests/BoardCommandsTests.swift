@testable import CharkleCore
import Foundation
import Testing

@Suite("Moodboard Geometry, Commands & Tidy v2")
struct BoardCommandsTests {
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
    private let actionTime = Date(timeIntervalSince1970: 1_700_001_000)

    private func makeImage(
        id: UUID = UUID(),
        x: Double,
        y: Double,
        w: Double = 200,
        h: Double = 140,
        z: Int = 1,
        rotation: Double = 0,
        locked: Bool = false,
        order: Int = 0
    ) -> BoardNode {
        BoardNode(
            id: id,
            kind: .assetRef(assetID: UUID(), crop: nil, weight: 1, autoplayLoop: false),
            frame: BoardRect(x: x, y: y, width: w, height: h),
            zIndex: z,
            rotationDegrees: rotation,
            isLocked: locked,
            editorialOrder: order,
            updatedAt: baseTime
        )
    }

    @Test("Align uses rotated AABB so a 45° node's visual edge aligns precisely with a locked reference")
    func alignRotatedNodeToLockedAnchor() throws {
        let anchor = makeImage(x: 100, y: 80, w: 120, h: 120, z: 1, locked: true)
        let rotated = makeImage(x: 340, y: 260, w: 200, h: 100, z: 2, rotation: 45)
        let untouched = makeImage(x: 900, y: 900, w: 100, h: 100, z: 3)
        let doc = MoodboardDocument(title: "Align", mode: .freeform, nodes: [anchor, rotated, untouched])

        let leftAligned = BoardCommands.align(doc, ids: [anchor.id, rotated.id], to: .left, now: actionTime)
        let anchorAfter = try #require(leftAligned.nodes.first { $0.id == anchor.id })
        let rotatedAfter = try #require(leftAligned.nodes.first { $0.id == rotated.id })
        let untouchedAfter = try #require(leftAligned.nodes.first { $0.id == untouched.id })

        #expect(anchorAfter.frame == anchor.frame)
        #expect(anchorAfter.updatedAt == baseTime)
        #expect(untouchedAfter.updatedAt == baseTime)
        #expect(rotatedAfter.updatedAt == actionTime)

        let visualBox = BoardGeometry.rotatedBoundingBox(of: rotatedAfter)
        #expect(abs(visualBox.minX - anchor.frame.minX) < 1e-6)
        #expect(rotatedAfter.rotationDegrees == 45)

        let bottomAligned = BoardCommands.align(doc, ids: [anchor.id, rotated.id], to: .bottom, now: actionTime)
        let bottomRotated = try #require(bottomAligned.nodes.first { $0.id == rotated.id })
        let bottomBox = BoardGeometry.rotatedBoundingBox(of: bottomRotated)
        let expectedMaxY = max(anchor.frame.maxY, BoardGeometry.rotatedBoundingBox(of: rotated).maxY)
        #expect(abs(bottomBox.maxY - expectedMaxY) < 1e-6)
    }

    @Test("Distribute spaces intermediate nodes evenly along horizontal and vertical axes")
    func distributeSpacing() throws {
        let n1 = makeImage(x: 0, y: 0, w: 100, h: 80)
        let n2 = makeImage(x: 130, y: 10, w: 100, h: 80)
        let n3 = makeImage(x: 500, y: 0, w: 100, h: 80)
        let doc = MoodboardDocument(title: "Distribute", mode: .freeform, nodes: [n1, n2, n3])

        let distributed = BoardCommands.distribute(doc, ids: [n1.id, n2.id, n3.id], axis: .horizontal, now: actionTime)
        let a = try #require(distributed.nodes.first { $0.id == n1.id })
        let b = try #require(distributed.nodes.first { $0.id == n2.id })
        let c = try #require(distributed.nodes.first { $0.id == n3.id })

        // Span 600, total width 300 -> gap = 150 -> middle starts at 250
        #expect(abs(a.frame.x - 0) < 1e-6)
        #expect(abs(b.frame.x - 250) < 1e-6)
        #expect(abs(c.frame.x - 500) < 1e-6)
        #expect(a.updatedAt == baseTime)
        #expect(b.updatedAt == actionTime)
        #expect(c.updatedAt == baseTime)
    }

    @Test("Layer moves minimize updatedAt churn, keep strata separate, and skip locked nodes")
    func layerOrderMinimalChurn() throws {
        let group = BoardNode(
            kind: .groupFrame(title: "G", tint: .neutral),
            frame: BoardRect(x: 0, y: 0, width: 400, height: 300),
            zIndex: -10,
            updatedAt: baseTime
        )
        let c1 = makeImage(x: 10, y: 10, z: 1)
        let c2 = makeImage(x: 20, y: 20, z: 2)
        let c3 = makeImage(x: 30, y: 30, z: 3)
        let locked = makeImage(x: 40, y: 40, z: 4, locked: true)
        let doc = MoodboardDocument(title: "ZOrder", mode: .freeform, nodes: [group, c1, c2, c3, locked])

        // Bring c1 to front: only c1 changes!
        let front = BoardCommands.moveLayer(doc, ids: [c1.id], .front, now: actionTime)
        #expect(front.nodes.first { $0.id == c1.id }?.zIndex == 5)
        #expect(front.nodes.first { $0.id == c1.id }?.updatedAt == actionTime)
        #expect(front.nodes.first { $0.id == c2.id }?.updatedAt == baseTime)
        #expect(front.nodes.first { $0.id == c3.id }?.updatedAt == baseTime)
        #expect(front.nodes.first { $0.id == group.id }?.updatedAt == baseTime)

        // Step c1 forward over c2: only c1 and c2 swap zIndex
        let forward = BoardCommands.moveLayer(doc, ids: [c1.id], .forward, now: actionTime)
        #expect(forward.nodes.first { $0.id == c1.id }?.zIndex == 2)
        #expect(forward.nodes.first { $0.id == c2.id }?.zIndex == 1)
        #expect(forward.nodes.first { $0.id == c3.id }?.updatedAt == baseTime)

        // Locked node cannot move layers
        let lockedAttempt = BoardCommands.moveLayer(doc, ids: [locked.id], .back, now: actionTime)
        #expect(lockedAttempt == doc)
    }

    @Test("Proportional similarity scaling preserves rotated node corners within 1e-9 and clamps note font >= 12pt")
    func proportionalScaleSimilarity() throws {
        let n1 = makeImage(x: 100, y: 120, w: 180, h: 90, rotation: 33)
        let n2 = makeImage(x: 340, y: 210, w: 120, h: 160, rotation: -67)
        let note = BoardNode(
            kind: .note(title: "T", text: "Note", style: .paper, fontSize: 14),
            frame: BoardRect(x: 200, y: 340, width: 220, height: 150),
            zIndex: 3,
            rotationDegrees: 19,
            updatedAt: baseTime
        )
        let doc = MoodboardDocument(title: "Scale", mode: .freeform, nodes: [n1, n2, note])
        let anchor = BoardPoint(x: 50, y: 75)
        let factor = 1.65

        let scaled = BoardCommands.scale(doc, ids: [n1.id, n2.id, note.id], factor: factor, anchor: anchor, now: actionTime)
        for original in [n1, n2, note] {
            let after = try #require(scaled.nodes.first { $0.id == original.id })
            #expect(after.rotationDegrees == original.rotationDegrees)
            let beforeCorners = BoardGeometry.rotatedCorners(of: original.frame, degrees: original.rotationDegrees)
            let afterCorners = BoardGeometry.rotatedCorners(of: after.frame, degrees: after.rotationDegrees)
            for (bc, ac) in zip(beforeCorners, afterCorners) {
                let expectedX = anchor.x + (bc.x - anchor.x) * factor
                let expectedY = anchor.y + (bc.y - anchor.y) * factor
                #expect(abs(ac.x - expectedX) < 1e-9)
                #expect(abs(ac.y - expectedY) < 1e-9)
            }
        }
        // Check note font scaled and rounded to 0.5
        if case .note(_, _, _, let scaledFont) = try #require(scaled.nodes.first { $0.id == note.id }).kind {
            #expect(scaledFont == 23.0)
        } else {
            Issue.record("Expected note node")
        }

        // Shrinking hard never pushes note font below 12pt and respects uniform minSide floor
        let shrunk = BoardCommands.scale(doc, ids: [n1.id, note.id], factor: 0.05, anchor: anchor, minSide: 24, now: actionTime)
        let shrunkN1 = try #require(shrunk.nodes.first { $0.id == n1.id })
        #expect(shrunkN1.frame.height >= 24.0 - 1e-9)
        if case .note(_, _, _, let shrunkFont) = try #require(shrunk.nodes.first { $0.id == note.id }).kind {
            #expect(shrunkFont >= 12.0)
        }
    }

    @Test("Duplicate and clipboard paste remap IDs, preserve internal connectors, drop external ones, and unlock copies")
    func duplicateAndClipboardFragment() throws {
        let a = makeImage(x: 100, y: 100, z: 1, locked: true)
        let b = BoardNode(kind: .note(title: "Note", text: "Hello", style: .sage, fontSize: 14),
                          frame: BoardRect(x: 340, y: 120, width: 200, height: 140), zIndex: 2, updatedAt: baseTime)
        let outside = makeImage(x: 700, y: 100, z: 3)
        let internalConn = BoardConnector(fromNodeID: a.id, toNodeID: b.id, label: "关系", colorHex: "#3D6A99", style: .elbow, dashed: true)
        let externalConn = BoardConnector(fromNodeID: b.id, toNodeID: outside.id, label: "外部")
        let doc = MoodboardDocument(title: "Copy", mode: .freeform, nodes: [a, b, outside], connectors: [internalConn, externalConn])

        let (dupDoc, dupIDs) = BoardCommands.duplicate(doc, ids: [a.id, b.id], offset: BoardPoint(x: 24, y: 24), now: actionTime)
        #expect(dupIDs.count == 2)
        #expect(dupIDs.isDisjoint(with: [a.id, b.id, outside.id]))
        #expect(dupDoc.nodes.count == 5)
        #expect(dupDoc.connectors.count == 3) // 2 original + 1 remapped internal
        let newConnectors = dupDoc.connectors.filter { $0.id != internalConn.id && $0.id != externalConn.id }
        let remapped = try #require(newConnectors.first)
        #expect(dupIDs.contains(remapped.fromNodeID) && dupIDs.contains(remapped.toNodeID))
        #expect(remapped.colorHex == "#3D6A99" && remapped.style == .elbow && remapped.dashed)
        #expect(dupDoc.nodes.filter { dupIDs.contains($0.id) }.allSatisfy { !$0.isLocked })

        // Fragment round-trip + paste around new center
        let frag = BoardCommands.fragment(from: doc, ids: [a.id, b.id])
        let data = try #require(frag.encodeData())
        let decoded = try #require(BoardFragment.decodeData(data))
        #expect(decoded == frag)
        let (pastedDoc, pastedIDs) = BoardCommands.paste(decoded, into: doc, around: BoardPoint(x: 1200, y: 800), now: actionTime)
        #expect(pastedIDs.count == 2)
        let pastedBounds = try #require(BoardGeometry.unionBoundingBox(of: pastedDoc.nodes.filter { pastedIDs.contains($0.id) }))
        #expect(abs(pastedBounds.midX - 1200) < 1e-6 && abs(pastedBounds.midY - 800) < 1e-6)
    }

    @Test("Group (⌘G), Ungroup (⇧⌘G), Delete with lock protection, Connector edits, and Export Subset")
    func groupUngroupDeleteAndSubset() throws {
        let a = makeImage(x: 100, y: 100, z: 5)
        let b = makeImage(x: 340, y: 120, z: 6)
        let locked = makeImage(x: 700, y: 100, z: 7, locked: true)
        let conn = BoardConnector(fromNodeID: a.id, fromAnchor: .trailing, toNodeID: b.id, toAnchor: .leading, label: "流向")
        let insideStroke = InkStroke(points: [.init(x: 150, y: 150), .init(x: 200, y: 170)], colorHex: "#D95D48", lineWidth: 4)
        let farStroke = InkStroke(points: [.init(x: 2000, y: 2000), .init(x: 2100, y: 2100)], colorHex: "#2C3038", lineWidth: 4)
        let doc = MoodboardDocument(title: "Ops", mode: .freeform, nodes: [a, b, locked], connectors: [conn], inkStrokes: [insideStroke, farStroke])

        // Group A + B
        let (grouped, groupID) = try #require(BoardCommands.group(doc, ids: [a.id, b.id], title: "主角", tint: .ocean, now: actionTime))
        let groupNode = try #require(grouped.nodes.first { $0.id == groupID })
        #expect(groupNode.zIndex < min(a.zIndex, b.zIndex))
        #expect(Set(BoardGeometry.groupMembers(for: groupNode, in: grouped.nodes)) == [a.id, b.id])

        // Nested group is rejected
        #expect(BoardCommands.group(grouped, ids: [groupID, locked.id], now: actionTime) == nil)

        // Ungroup removes ONLY the group frame, leaving cards intact
        let ungrouped = BoardCommands.ungroup(grouped, groupID: groupID)
        #expect(!ungrouped.nodes.contains { $0.id == groupID })
        #expect(ungrouped.nodes.contains { $0.id == a.id } && ungrouped.nodes.contains { $0.id == b.id })

        // Delete skips locked node and prunes orphan connectors atomically
        let afterDelete = BoardCommands.delete(doc, ids: [a.id, locked.id])
        #expect(!afterDelete.nodes.contains { $0.id == a.id })
        #expect(afterDelete.nodes.contains { $0.id == locked.id })
        #expect(afterDelete.connectors.isEmpty)

        // Reverse connector swaps both endpoints and anchors
        let reversed = BoardCommands.reverseConnector(doc, id: conn.id, now: actionTime)
        let revConn = try #require(reversed.connectors.first { $0.id == conn.id })
        #expect(revConn.fromNodeID == b.id && revConn.toNodeID == a.id)
        #expect(revConn.fromAnchor == .leading && revConn.toAnchor == .trailing)

        // Export subset includes selected nodes, internal connectors, and intersecting strokes only
        let subset = BoardCommands.exportSubset(doc, ids: [a.id, b.id])
        #expect(Set(subset.nodes.map(\.id)) == [a.id, b.id])
        #expect(subset.connectors.map(\.id) == [conn.id])
        #expect(subset.inkStrokes.map(\.id) == [insideStroke.id])

        // Content bounding box includes far ink stroke
        let fullBounds = try #require(BoardGeometry.contentBoundingBox(of: doc))
        #expect(fullBounds.maxX >= 2100 && fullBounds.maxY >= 2100)
    }

    @Test("dealFrames preserves aspect ratios and avoids overlapping existing cards")
    func dealFramesAvoidsOverlap() {
        let occupied = [BoardRect(x: 400, y: 260, width: 280, height: 200)]
        let sizes = [
            BoardSize(width: 240, height: 360),
            BoardSize(width: 240, height: 150),
            BoardSize(width: 240, height: 240)
        ]
        let placed = BoardGeometry.dealFrames(sizes: sizes, around: BoardPoint(x: 540, y: 360), avoiding: occupied, gap: 20)
        #expect(placed.count == 3)
        for (rect, size) in zip(placed, sizes) {
            #expect(abs(rect.width - size.width) < 1e-6 && abs(rect.height - size.height) < 1e-6)
            #expect(!BoardGeometry.intersects(rect, occupied[0], margin: 8))
        }
        // Placed cards do not overlap each other
        for i in 0..<placed.count {
            for j in (i + 1)..<placed.count {
                #expect(!BoardGeometry.intersects(placed[i], placed[j], margin: 0))
            }
        }
    }

    @Test("Tidy v2 preserves spatial reading order, keeps GroupFrame as an enclosing container, avoids locked obstacles, and never mutates editorialOrder")
    func tidyV2PreservesGroupsSpatialOrderAndLockedObstacles() throws {
        // Deliberately reversed editorialOrder vs visual spatial X order
        let leftCard = makeImage(x: 80, y: 80, w: 180, h: 140, z: 1, order: 99)
        let rightCard = makeImage(x: 360, y: 90, w: 180, h: 140, z: 2, order: 1)

        // Group frame enclosing 2 cards
        let group = BoardNode(
            kind: .groupFrame(title: "角色参考", tint: .sage),
            frame: BoardRect(x: 80, y: 320, width: 460, height: 260),
            zIndex: -10,
            editorialOrder: 50,
            updatedAt: baseTime
        )
        let gChild1 = makeImage(x: 110, y: 380, w: 160, h: 120, z: 3, order: 77)
        let gChild2 = makeImage(x: 300, y: 385, w: 160, h: 120, z: 4, order: 2)

        // Locked obstacle sitting in the way of row 1
        let obstacle = makeImage(x: 240, y: 75, w: 160, h: 150, z: 10, locked: true, order: 0)

        let doc = MoodboardDocument(
            title: "TidyV2",
            mode: .freeform,
            nodes: [leftCard, rightCard, group, gChild1, gChild2, obstacle]
        )

        let tidied = EditorialLayoutSolver.tidyNodesInFreeform(document: doc, selectedNodeIDs: [], assetsByID: [:])
        let leftAfter = try #require(tidied.nodes.first { $0.id == leftCard.id })
        let rightAfter = try #require(tidied.nodes.first { $0.id == rightCard.id })
        let groupAfter = try #require(tidied.nodes.first { $0.id == group.id })
        let gChild1After = try #require(tidied.nodes.first { $0.id == gChild1.id })
        let gChild2After = try #require(tidied.nodes.first { $0.id == gChild2.id })
        let obstacleAfter = try #require(tidied.nodes.first { $0.id == obstacle.id })

        // 1. editorialOrder untouched
        #expect(leftAfter.editorialOrder == 99)
        #expect(rightAfter.editorialOrder == 1)
        #expect(groupAfter.editorialOrder == 50)

        // 2. Spatial order preserved (left stays before right; gChild1 stays left of gChild2)
        #expect(leftAfter.frame.minX <= rightAfter.frame.minX || leftAfter.frame.minY < rightAfter.frame.minY)
        #expect(gChild1After.frame.minX < gChild2After.frame.minX)

        // 3. GroupFrame is NEVER flattened into a 60pt strip and still encloses both children!
        #expect(groupAfter.frame.height >= 160)
        let membersAfter = Set(BoardGeometry.groupMembers(for: groupAfter, in: tidied.nodes))
        #expect(membersAfter == [gChild1.id, gChild2.id])

        // 4. Locked obstacle stays put and no unlocked block collides with it
        #expect(obstacleAfter.frame == obstacle.frame)
        for node in tidied.nodes where !node.isLocked && node.id != gChild1.id && node.id != gChild2.id {
            #expect(!BoardGeometry.intersects(node.frame, obstacleAfter.frame, margin: 0))
        }
    }
}
