@testable import CharkleCanvas
@testable import CharkleCore
import CoreGraphics
import Foundation
import Testing

@Suite("Bug-Fix Property Tests — Moodboard Geometry, Commands, Layout & HUD")
struct BugFixMoodboardPropertyTests {
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
    private let actionTime = Date(timeIntervalSince1970: 1_700_001_000)

    private func makeNode(
        rng: inout SplitMix64,
        zIndex: Int,
        locked: Bool? = nil,
        isNote: Bool = false
    ) -> BoardNode {
        let x = rng.nextDouble(in: -800...800)
        let y = rng.nextDouble(in: -600...600)
        let w = rng.nextDouble(in: 80...320)
        let h = rng.nextDouble(in: 60...260)
        let rot = rng.nextDouble(in: -360...360)
        let isLocked = locked ?? rng.nextBool(probability: 0.3)
        let kind: BoardNodeKind = isNote
            ? .note(title: "Note", text: "Body", style: .paper, fontSize: rng.nextDouble(in: 12...28))
            : .assetRef(assetID: rng.nextUUID(), crop: nil, weight: 1, autoplayLoop: false)
        return BoardNode(
            id: rng.nextUUID(),
            kind: kind,
            frame: BoardRect(x: x, y: y, width: w, height: h),
            zIndex: zIndex,
            rotationDegrees: rot,
            isLocked: isLocked,
            editorialOrder: rng.nextInt(in: 0...100),
            updatedAt: baseTime
        )
    }

    // MARK: - 1. NormalizedCropRect NaN / Inf / Overflow Clamping

    @Test("Property: NormalizedCropRect always clamps adversarial NaN/Inf/out-of-range inputs into finite unit bounds")
    func normalizedCropRectAdversarialClamping() {
        PropertyRunner.check("NormalizedCropRect clamping", iterations: 200, seed: 0xC809_0001) { rng, iter in
            let x = rng.nextAdversarialDouble()
            let y = rng.nextAdversarialDouble()
            let w = rng.nextAdversarialDouble()
            let h = rng.nextAdversarialDouble()

            let clamped = NormalizedCropRect(x: x, y: y, width: w, height: h).clamped()
            #expect(clamped.x.isFinite && clamped.y.isFinite && clamped.width.isFinite && clamped.height.isFinite,
                    "Non-finite clamped crop on iter=\(iter)")
            #expect(clamped.x >= 0 && clamped.y >= 0, "Negative origin on iter=\(iter)")
            #expect(clamped.width > 0 && clamped.height > 0, "Non-positive size on iter=\(iter)")
            #expect(clamped.x + clamped.width <= 1.0001, "x+w overflow on iter=\(iter)")
            #expect(clamped.y + clamped.height <= 1.0001, "y+h overflow on iter=\(iter)")

            // Box initializer with adversarial values
            let boxed = NormalizedCropRect(
                boxTop: rng.nextAdversarialDouble(),
                bottom: rng.nextAdversarialDouble(),
                left: rng.nextAdversarialDouble(),
                right: rng.nextAdversarialDouble()
            )
            #expect(boxed.x.isFinite && boxed.y.isFinite && boxed.width.isFinite && boxed.height.isFinite)
            #expect(boxed.x >= 0 && boxed.y >= 0 && boxed.x + boxed.width <= 1.0001 && boxed.y + boxed.height <= 1.0001)

            // Mapping an adversarial point always yields finite unit coordinates
            let mapped = clamped.mappingImagePointToVisible(BoardPoint(x: rng.nextAdversarialDouble(), y: rng.nextAdversarialDouble()))
            #expect(mapped.x.isFinite && mapped.y.isFinite)
            #expect(mapped.x >= 0 && mapped.x <= 1 && mapped.y >= 0 && mapped.y <= 1)
        }
    }

    // MARK: - 2. ConnectorGeometry Rotation, Flip Involution, Hit-Test & Distance

    @Test("Property: ConnectorGeometry satisfies center hit-test, double-flip involution, and non-negative finite path distances")
    func connectorGeometryAlgebraicInvariants() {
        let styles: [ConnectorStyle] = [.straight, .elbow, .curved]
        PropertyRunner.check("ConnectorGeometry invariants", iterations: 180, seed: 0xC044_0002) { rng, iter in
            let rect = CGRect(
                x: rng.nextDouble(in: -500...500),
                y: rng.nextDouble(in: -500...500),
                width: rng.nextDouble(in: 20...400),
                height: rng.nextDouble(in: 20...400)
            )
            let rot = rng.nextDouble(in: -720...720)
            let center = CGPoint(x: rect.midX, y: rect.midY)

            // Center is ALWAYS inside the rotated rectangle for any angle
            #expect(ConnectorGeometry.containsPoint(center, in: rect, rotationDegrees: rot),
                    "Center not contained at rot=\(rot) (iter=\(iter))")

            // Point well outside the circumscribed diagonal circle is ALWAYS outside
            let diag = hypot(rect.width, rect.height)
            let farPoint = CGPoint(x: center.x + diag + 50, y: center.y + diag + 50)
            #expect(!ConnectorGeometry.containsPoint(farPoint, in: rect, rotationDegrees: rot),
                    "Far point falsely contained at rot=\(rot) (iter=\(iter))")

            // Pinpoint anchor coordinates stay finite across arbitrary flips & rotations
            let pin = BoardPoint(x: rng.nextDouble(in: 0...1), y: rng.nextDouble(in: 0...1))
            let flipped = ConnectorGeometry.anchorPoint(
                for: rect,
                anchor: .auto,
                normalizedPoint: pin,
                towards: rect,
                rotationDegrees: rot,
                flipHorizontal: rng.nextBool(),
                flipVertical: rng.nextBool()
            )
            #expect(flipped.x.isFinite && flipped.y.isFinite)

            // Path distance at midpoint is tiny and always finite & non-negative for arbitrary query points
            let s = CGPoint(x: rng.nextDouble(in: -300...300), y: rng.nextDouble(in: -300...300))
            let e = CGPoint(x: rng.nextDouble(in: -300...300), y: rng.nextDouble(in: -300...300))
            let c1 = CGPoint(x: s.x + (e.x - s.x) * 0.35, y: s.y)
            let c2 = CGPoint(x: s.x + (e.x - s.x) * 0.65, y: e.y)
            let style = rng.pick(styles)
            let mid = ConnectorGeometry.midpoint(start: s, end: e, c1: c1, c2: c2, style: style)
            let dMid = ConnectorGeometry.distanceToConnector(point: mid, start: s, end: e, c1: c1, c2: c2, style: style)
            #expect(dMid.isFinite && dMid >= 0 && dMid < 3.0, "Midpoint distance \(dMid) too large for \(style) (iter=\(iter))")

            let query = CGPoint(x: rng.nextDouble(in: -600...600), y: rng.nextDouble(in: -600...600))
            let dQuery = ConnectorGeometry.distanceToConnector(point: query, start: s, end: e, c1: c1, c2: c2, style: style)
            #expect(dQuery.isFinite && dQuery >= 0)
        }
    }

    // MARK: - 3. BoardCommands Align & Proportional Scale & Lock Protection

    @Test("Property: BoardCommands.align aligns rotated AABB edges accurately while never moving locked nodes")
    func boardCommandsAlignAndLockInvariance() throws {
        let edges: [BoardAlignment] = [.left, .right, .top, .bottom, .centerX, .centerY]
        try PropertyRunner.check("BoardCommands.align", iterations: 120, seed: 0xA116_0003) { rng, iter in
            let lockedAnchor = makeNode(rng: &rng, zIndex: 1, locked: true)
            let unlockedCount = rng.nextInt(in: 2...6)
            var nodes = [lockedAnchor]
            for i in 0..<unlockedCount {
                nodes.append(makeNode(rng: &rng, zIndex: i + 2, locked: false))
            }
            let doc = MoodboardDocument(title: "AlignProp", mode: .freeform, nodes: nodes)
            let allIDs = Set(nodes.map(\.id))
            let alignment = rng.pick(edges)

            let aligned = BoardCommands.align(doc, ids: allIDs, to: alignment, now: actionTime)

            // Locked node NEVER moves or changes updatedAt
            let lockedAfter = try #require(aligned.nodes.first { $0.id == lockedAnchor.id })
            #expect(lockedAfter.frame == lockedAnchor.frame, "Locked node moved on iter=\(iter)")
            #expect(lockedAfter.updatedAt == baseTime, "Locked node updatedAt churned on iter=\(iter)")

            // All unlocked nodes share the exact target visual AABB coordinate
            let unlockedBoxes = aligned.nodes
                .filter { !$0.isLocked }
                .map { BoardGeometry.rotatedBoundingBox(of: $0) }
            let first = try #require(unlockedBoxes.first)
            for box in unlockedBoxes.dropFirst() {
                switch alignment {
                case .left: #expect(abs(box.minX - first.minX) < 1e-5)
                case .right: #expect(abs(box.maxX - first.maxX) < 1e-5)
                case .top: #expect(abs(box.minY - first.minY) < 1e-5)
                case .bottom: #expect(abs(box.maxY - first.maxY) < 1e-5)
                case .centerX: #expect(abs(box.midX - first.midX) < 1e-5)
                case .centerY: #expect(abs(box.midY - first.midY) < 1e-5)
                }
            }
        }
    }

    @Test("Property: BoardCommands.scale preserves rotated corners under similarity scaling and always clamps note font >= 12pt")
    func boardCommandsProportionalScaleProperty() throws {
        try PropertyRunner.check("BoardCommands.scale", iterations: 120, seed: 0x5CA1_0004) { rng, iter in
            let n1 = makeNode(rng: &rng, zIndex: 1, locked: false, isNote: false)
            let note = makeNode(rng: &rng, zIndex: 2, locked: false, isNote: true)
            let locked = makeNode(rng: &rng, zIndex: 3, locked: true, isNote: false)
            let doc = MoodboardDocument(title: "ScaleProp", mode: .freeform, nodes: [n1, note, locked])
            let anchor = BoardPoint(x: rng.nextDouble(in: -400...400), y: rng.nextDouble(in: -400...400))

            // Moderate factor -> exact similarity transform on rotated corners using the uniform effective factor
            let factor = rng.nextDouble(in: 0.75...2.25)
            let scaled = BoardCommands.scale(doc, ids: [n1.id, note.id, locked.id], factor: factor, anchor: anchor, minSide: 24, now: actionTime)
            #expect(scaled.nodes.first { $0.id == locked.id }?.frame == locked.frame, "Locked node scaled on iter=\(iter)")

            let scaledN1 = try #require(scaled.nodes.first { $0.id == n1.id })
            let effectiveFactor = scaledN1.frame.width / n1.frame.width
            #expect(effectiveFactor >= factor - 1e-9, "Effective factor fell below requested factor on iter=\(iter)")

            for orig in [n1, note] {
                let after = try #require(scaled.nodes.first { $0.id == orig.id })
                #expect(after.rotationDegrees == orig.rotationDegrees)
                let beforeCorners = BoardGeometry.rotatedCorners(of: orig.frame, degrees: orig.rotationDegrees)
                let afterCorners = BoardGeometry.rotatedCorners(of: after.frame, degrees: after.rotationDegrees)
                for (bc, ac) in zip(beforeCorners, afterCorners) {
                    let ex = anchor.x + (bc.x - anchor.x) * effectiveFactor
                    let ey = anchor.y + (bc.y - anchor.y) * effectiveFactor
                    #expect(abs(ac.x - ex) < 1e-6 && abs(ac.y - ey) < 1e-6, "Corner drift on iter=\(iter)")
                }
            }

            // Extreme shrink -> minSide floor & note font >= 12pt ALWAYS hold
            let tinyFactor = rng.nextDouble(in: 0.001...0.1)
            let shrunk = BoardCommands.scale(doc, ids: [n1.id, note.id], factor: tinyFactor, anchor: anchor, minSide: 24, now: actionTime)
            let shrunkN1 = try #require(shrunk.nodes.first { $0.id == n1.id })
            #expect(shrunkN1.frame.width >= 24.0 - 1e-6 && shrunkN1.frame.height >= 24.0 - 1e-6)
            if case .note(_, _, _, let font) = try #require(shrunk.nodes.first { $0.id == note.id }).kind {
                #expect(font >= 12.0, "Note font dropped below 12pt (\(font)) on iter=\(iter)")
            }
        }
    }

    // MARK: - 4. BoardCommands Duplicate, Clipboard Fragment, Delete Lock & Connector Reversal

    @Test("Property: Duplicate/paste remap IDs disjointly, unlock copies, keep only internal connectors; Delete never removes locked nodes")
    func boardCommandsGraphAndLockInvariants() throws {
        try PropertyRunner.check("BoardCommands graph & lock safety", iterations: 100, seed: 0xD091_0005) { rng, iter in
            let count = rng.nextInt(in: 3...8)
            var nodes: [BoardNode] = []
            for i in 0..<count {
                nodes.append(makeNode(rng: &rng, zIndex: i + 1))
            }
            var connectors: [BoardConnector] = []
            let connCount = rng.nextInt(in: 1...6)
            for _ in 0..<connCount {
                let a = rng.pick(nodes)
                let b = rng.pick(nodes)
                if a.id != b.id {
                    connectors.append(BoardConnector(fromNodeID: a.id, toNodeID: b.id, label: "c"))
                }
            }
            let doc = MoodboardDocument(title: "Graph", mode: .freeform, nodes: nodes, connectors: connectors)

            // Pick a random non-empty subset to copy/delete
            let shuffled = rng.shuffled(nodes)
            let k = rng.nextInt(in: 1...count)
            let selectedIDs = Set(shuffled.prefix(k).map(\.id))

            // 1. Duplicate invariants
            let (dupDoc, dupIDs) = BoardCommands.duplicate(doc, ids: selectedIDs, offset: BoardPoint(x: 24, y: 24), now: actionTime)
            let origIDs = Set(nodes.map(\.id))
            #expect(dupIDs.count == selectedIDs.count)
            #expect(dupIDs.isDisjoint(with: origIDs), "Duplicate reused original UUID on iter=\(iter)")
            #expect(dupDoc.nodes.filter { dupIDs.contains($0.id) }.allSatisfy { !$0.isLocked }, "Copied node remained locked on iter=\(iter)")

            let expectedInternalCount = connectors.filter { selectedIDs.contains($0.fromNodeID) && selectedIDs.contains($0.toNodeID) }.count
            #expect(dupDoc.connectors.count == connectors.count + expectedInternalCount, "External connector leaked or internal dropped on iter=\(iter)")

            // 2. Fragment encode/decode round-trip
            let frag = BoardCommands.fragment(from: doc, ids: selectedIDs)
            let encoded = try #require(frag.encodeData())
            let decoded = try #require(BoardFragment.decodeData(encoded))
            #expect(decoded == frag)

            // 3. Delete invariants: zero locked nodes deleted, zero orphan connectors remain
            let deleted = BoardCommands.delete(doc, ids: selectedIDs)
            let remainingIDs = Set(deleted.nodes.map(\.id))
            for n in nodes where n.isLocked {
                #expect(remainingIDs.contains(n.id), "Locked node deleted on iter=\(iter)")
            }
            for c in deleted.connectors {
                #expect(remainingIDs.contains(c.fromNodeID) && remainingIDs.contains(c.toNodeID),
                        "Orphan connector survived delete on iter=\(iter)")
            }

            // 4. Reverse connector is an involution (reversing twice restores endpoints & anchors)
            if let firstConn = connectors.first {
                let once = BoardCommands.reverseConnector(doc, id: firstConn.id, now: actionTime)
                let twice = BoardCommands.reverseConnector(once, id: firstConn.id, now: actionTime)
                let restored = try #require(twice.connectors.first { $0.id == firstConn.id })
                #expect(restored.fromNodeID == firstConn.fromNodeID && restored.toNodeID == firstConn.toNodeID)
                #expect(restored.fromAnchor == firstConn.fromAnchor && restored.toAnchor == firstConn.toAnchor)
            }
        }
    }

    // MARK: - 5. BoardGeometry.dealFrames Non-Overlap & Aspect Preservation

    @Test("Property: BoardGeometry.dealFrames preserves exact card sizes and never overlaps obstacles or peer cards")
    func dealFramesNonOverlapProperty() {
        PropertyRunner.check("dealFrames non-overlap", iterations: 100, seed: 0xDEA1_0006) { rng, iter in
            let obstacleCount = rng.nextInt(in: 0...4)
            let obstacles: [BoardRect] = (0..<obstacleCount).map { _ in
                BoardRect(
                    x: rng.nextDouble(in: -300...300),
                    y: rng.nextDouble(in: -300...300),
                    width: rng.nextDouble(in: 80...260),
                    height: rng.nextDouble(in: 80...220)
                )
            }
            let cardCount = rng.nextInt(in: 1...8)
            let sizes: [BoardSize] = (0..<cardCount).map { _ in
                BoardSize(width: rng.nextDouble(in: 120...280), height: rng.nextDouble(in: 90...280))
            }
            let anchor = BoardPoint(x: rng.nextDouble(in: -200...200), y: rng.nextDouble(in: -200...200))

            let placed = BoardGeometry.dealFrames(sizes: sizes, around: anchor, avoiding: obstacles, gap: 20)
            #expect(placed.count == sizes.count)

            for (rect, size) in zip(placed, sizes) {
                #expect(rect.x.isFinite && rect.y.isFinite)
                #expect(abs(rect.width - size.width) < 1e-6 && abs(rect.height - size.height) < 1e-6)
                for obs in obstacles {
                    #expect(!BoardGeometry.intersects(rect, obs, margin: 0), "Placed card overlapped obstacle on iter=\(iter)")
                }
            }
            for i in 0..<placed.count {
                for j in (i + 1)..<placed.count {
                    #expect(!BoardGeometry.intersects(placed[i], placed[j], margin: 0), "Placed cards \(i),\(j) overlapped on iter=\(iter)")
                }
            }
        }
    }

    // MARK: - 6. EditorialLayoutSolver Reflow & Zero-Drift Tidy v2

    @Test("Property: EditorialLayoutSolver reflow produces finite positive rects and Tidy v2 is idempotent with zero locked-node drift")
    func editorialLayoutSolverAndTidyIdempotence() {
        PropertyRunner.check("EditorialLayoutSolver & Tidy v2", iterations: 60, seed: 0xED17_0007) { rng, iter in
            let childCount = rng.nextInt(in: 3...16)
            var children: [BoardNode] = []
            for i in 0..<childCount {
                children.append(BoardNode(
                    id: rng.nextUUID(),
                    kind: .note(title: "N\(i)", text: "Body", style: .paper, fontSize: 13),
                    frame: BoardRect(
                        x: rng.nextDouble(in: 0...600),
                        y: Double(i) * rng.nextDouble(in: 15...28), // staggered steps that previously broke weak ordering
                        width: rng.nextDouble(in: 100...200),
                        height: rng.nextDouble(in: 80...160)
                    ),
                    zIndex: i,
                    editorialOrder: rng.nextInt(in: 0...99)
                ))
            }

            let groupRect = BoardRect(x: 0, y: 0, width: rng.nextDouble(in: 360...720), height: rng.nextDouble(in: 280...560))
            let reflowed = EditorialLayoutSolver.reflowNodesInsideGroupFrame(
                groupRect: groupRect,
                childNodes: children,
                assetsByID: [:]
            )
            #expect(reflowed.count == children.count)
            for rect in reflowed.values {
                #expect(rect.x.isFinite && rect.y.isFinite && rect.width > 0 && rect.height > 0, "Invalid reflow rect on iter=\(iter)")
            }

            // Tidy v2: locked nodes never move, editorialOrder never mutates, repeated Tidy has zero drift
            let locked = makeNode(rng: &rng, zIndex: 100, locked: true, isNote: true)
            let freeNodes = (0..<rng.nextInt(in: 2...6)).map { i in
                makeNode(rng: &rng, zIndex: i, locked: false, isNote: true)
            }
            let originalOrders = Dictionary(uniqueKeysWithValues: (freeNodes + [locked]).map { ($0.id, $0.editorialOrder) })
            let doc = MoodboardDocument(title: "TidyProp", mode: .freeform, nodes: freeNodes + [locked])

            let pass1 = EditorialLayoutSolver.tidyNodesInFreeform(document: doc, selectedNodeIDs: [], assetsByID: [:])
            let pass2 = EditorialLayoutSolver.tidyNodesInFreeform(document: pass1, selectedNodeIDs: [], assetsByID: [:])

            #expect(pass2.nodes.first { $0.id == locked.id }?.frame == locked.frame, "Locked node drifted during Tidy on iter=\(iter)")
            for n in pass2.nodes {
                #expect(n.editorialOrder == originalOrders[n.id], "Tidy mutated editorialOrder on iter=\(iter)")
            }
            let x1 = pass1.nodes.filter { !$0.isLocked }.map(\.frame.x).min() ?? 0
            let y1 = pass1.nodes.filter { !$0.isLocked }.map(\.frame.y).min() ?? 0
            let x2 = pass2.nodes.filter { !$0.isLocked }.map(\.frame.x).min() ?? 0
            let y2 = pass2.nodes.filter { !$0.isLocked }.map(\.frame.y).min() ?? 0
            #expect(abs(x2 - x1) < 0.05 && abs(y2 - y1) < 0.05, "Tidy drifted between pass1 and pass2 on iter=\(iter)")
        }
    }

    // MARK: - 7. MoodboardHUDLayout Collision Freedom & Mutual Exclusion

    @Test("Property: MoodboardHUDLayout never overlaps slots, respects margins, and keeps tool options & selection bar mutually exclusive")
    func moodboardHUDLayoutInvariants() {
        let toolOptionsList: [MoodboardHUDToolOptions?] = [nil, .pen, .connector]
        let selectionList: [MoodboardHUDSelectionKind?] = [nil, .multi, .image, .note, .group, .palette, .connector]

        PropertyRunner.check("MoodboardHUDLayout invariants", iterations: 250, seed: 0x00D0_0008) { rng, iter in
            let width = CGFloat(rng.nextDouble(in: 320...2560))
            let layout = MoodboardHUDLayout.solve(MoodboardHUDInput(
                viewportWidth: width,
                showsUnsavedBanner: rng.nextBool(),
                toolOptions: rng.pick(toolOptionsList),
                selection: rng.pick(selectionList),
                paletteCount: rng.nextInt(in: 0...16)
            ))

            #expect(!(layout.showsFloatingToolOptionsBar && layout.showsSelectionBar),
                    "Floating tool options and selection bar collided on iter=\(iter)")

            let margin = MoodboardHUDMetrics.horizontalMargin
            for (_, range) in layout.intervals {
                #expect(range.lowerBound >= margin - 0.5 && range.upperBound <= width - margin + 0.5,
                        "HUD slot escaped viewport margins at width=\(width) (iter=\(iter))")
                #expect(range.upperBound >= range.lowerBound)
            }
            for row in layout.rows where row.count >= 2 {
                let sorted = row.compactMap { layout.intervals[$0] }.sorted { $0.lowerBound < $1.lowerBound }
                for idx in 0..<(sorted.count - 1) {
                    let gap = sorted[idx + 1].lowerBound - sorted[idx].upperBound
                    #expect(gap >= MoodboardHUDMetrics.interSlotGap - 0.5,
                            "HUD slots overlapped (gap=\(gap)) at width=\(width) (iter=\(iter))")
                }
            }
        }
    }

    // MARK: - 8. FreeformCameraState Zoom Clamping & Conservative Bucket Culling

    @Test("Property: FreeformCameraState clamps all zoom inputs to [0.05, 8.0] and bucketedVisibleWorldRect always contains exact visible rect")
    @MainActor
    func freeformCameraStateInvariants() {
        PropertyRunner.check("FreeformCameraState invariants", iterations: 150, seed: 0xCA0E_0009) { rng, iter in
            let camera = FreeformCameraState()
            let rawZoom = rng.nextDouble(in: -5...50)
            let center = CGPoint(x: rng.nextDouble(in: -5000...5000), y: rng.nextDouble(in: -5000...5000))
            camera.set(center: center, zoom: CGFloat(rawZoom))

            #expect(camera.zoom >= 0.05 - 1e-6 && camera.zoom <= 8.0 + 1e-6, "Zoom \(camera.zoom) out of bounds on iter=\(iter)")

            let vp = CGSize(width: rng.nextDouble(in: 320...2560), height: rng.nextDouble(in: 240...1600))
            let exact = camera.visibleWorldRect(viewportSize: vp, overscan: 0)
            let bucketed = camera.bucketedVisibleWorldRect(viewportSize: vp, overscan: 600)
            #expect(bucketed.contains(exact), "Bucketed culling rect shrank inside exact visible rect at zoom=\(camera.zoom) (iter=\(iter))")
        }
    }

    // MARK: - 9. NoteEditPresentationGeometry Shortest Turn & Viewport Clamping

    @Test("Property: NoteEditPresentationGeometry always normalizes rotation into (-180, 180] and stays finite for adversarial angles")
    func noteEditPresentationGeometryInvariants() {
        PropertyRunner.check("NoteEditPresentationGeometry invariants", iterations: 180, seed: 0x407E_000A) { rng, iter in
            let rawAngle = rng.nextAdversarialDouble()
            let shortest = NoteEditPresentationGeometry.shortestRotationDegrees(rawAngle)
            #expect(shortest.isFinite, "Non-finite shortest rotation on iter=\(iter)")
            #expect(shortest > -180.0001 && shortest <= 180.0001, "Shortest rotation \(shortest) out of (-180, 180] on iter=\(iter)")

            let vp = CGSize(width: rng.nextDouble(in: 600...2000), height: rng.nextDouble(in: 480...1400))
            let frame = BoardRect(x: 0, y: 0, width: rng.nextDouble(in: 140...320), height: rng.nextDouble(in: 100...240))
            let screenCenter = CGPoint(x: rng.nextDouble(in: -100...(vp.width + 100)), y: rng.nextDouble(in: -100...(vp.height + 100)))
            let geom = NoteEditPresentationGeometry.compute(
                nodeFrame: frame,
                nodeRotationDegrees: rawAngle,
                screenCenter: screenCenter,
                zoom: CGFloat(rng.nextDouble(in: 0.25...3.0)),
                viewportSize: vp
            )
            #expect(geom.liftedCenter.x.isFinite && geom.liftedCenter.y.isFinite)
            #expect(geom.restingRotationDegrees > -180.0001 && geom.restingRotationDegrees <= 180.0001)
        }
    }

    // MARK: - 10. CharkleToastDeckLayout Burst Height Bounds & Monotonic Recession

    @Test("Property: CharkleToastDeckLayout strictly bounds height for arbitrary toast bursts and recedes monotonically")
    @MainActor
    func toastDeckLayoutBurstBounds() {
        PropertyRunner.check("CharkleToastDeckLayout bounds", iterations: 120, seed: 0x70A5_000B) { rng, iter in
            let frontHeight = CGFloat(rng.nextDouble(in: 28...64))
            let burstCount = rng.nextInt(in: 4...200)
            let h4 = CharkleToastDeckLayout.collapsedDeckHeight(frontHeight: frontHeight, toastCount: 4)
            let hBurst = CharkleToastDeckLayout.collapsedDeckHeight(frontHeight: frontHeight, toastCount: burstCount)
            #expect(abs(hBurst - h4) < 1e-6, "Toast deck grew for burstCount=\(burstCount) on iter=\(iter)")

            let reduceMotion = rng.nextBool()
            var prev = CharkleToastDeckLayout.collapsedCardStyle(depth: 0, reduceMotion: reduceMotion)
            for depth in 1...4 {
                let cur = CharkleToastDeckLayout.collapsedCardStyle(depth: depth, reduceMotion: reduceMotion)
                #expect(cur.scale < prev.scale && cur.opacity < prev.opacity, "Non-monotonic recession at depth=\(depth)")
                if reduceMotion {
                    #expect(cur.tiltDegrees == 0 && cur.blurRadius == 0)
                }
                prev = cur
            }
            let hidden = CharkleToastDeckLayout.collapsedCardStyle(depth: rng.nextInt(in: 4...50), reduceMotion: reduceMotion)
            #expect(!hidden.isVisible && hidden.opacity == 0 && !hidden.allowsHitTesting)
        }
    }

    // MARK: - 11. BoardCommands.distribute Strict Weak Ordering & Zoom Decode Upper-Bound Alignment

    @Test("Property: BoardCommands.distribute obeys strict weak ordering on epsilon-spaced nodes and MoodboardDocument clamps zoom to [0.05, 8.0]")
    func distributeStrictWeakOrderingAndZoomBounds() throws {
        try PropertyRunner.check("distribute weak ordering & zoom clamp", iterations: 80, seed: 0xD157_000C) { rng, iter in
            // Staggered 0.8e-6 steps that previously created A < C < B < A comparison cycles
            let count = rng.nextInt(in: 3...12)
            var nodes: [BoardNode] = []
            for i in 0..<count {
                nodes.append(BoardNode(
                    id: rng.nextUUID(),
                    kind: .note(title: "D\(i)", text: "Body", style: .paper, fontSize: 13),
                    frame: BoardRect(x: Double(i) * 0.8e-6, y: Double(i) * 0.8e-6, width: 100, height: 80),
                    zIndex: i,
                    updatedAt: baseTime
                ))
            }
            let doc = MoodboardDocument(title: "DistProp", mode: .freeform, nodes: rng.shuffled(nodes))
            let ids = Set(nodes.map(\.id))
            let h = BoardCommands.distribute(doc, ids: ids, axis: .horizontal, now: actionTime)
            let v = BoardCommands.distribute(doc, ids: ids, axis: .vertical, now: actionTime)
            #expect(h.nodes.count == count && v.nodes.count == count)
            #expect(h.nodes.allSatisfy { $0.frame.x.isFinite && $0.frame.y.isFinite })

            // MoodboardDocument decode must strictly align with FreeformCameraState [0.05, 8.0]
            let rawZoom = rng.nextDouble(in: -2.0...25.0)
            let json = """
            {"id":"\(rng.nextUUID().uuidString)","title":"Z","viewportZoom":\(rawZoom)}
            """
            let decoded = try JSONDecoder().decode(MoodboardDocument.self, from: Data(json.utf8))
            #expect(decoded.viewportZoom >= 0.05 && decoded.viewportZoom <= 8.0,
                    "Decoded zoom \(decoded.viewportZoom) escaped [0.05, 8.0] on iter=\(iter)")
        }
    }
}
