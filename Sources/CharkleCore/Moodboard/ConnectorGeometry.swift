import CoreGraphics
import Foundation

/// Shared connector path routing geometry used by both live SwiftUI Canvas and High-DPI Exporter.
public nonisolated enum ConnectorGeometry {
    /// Rotates a point clockwise around `center` in y-down canvas coordinates.
    public static func rotatedPoint(_ point: CGPoint, around center: CGPoint, degrees: Double) -> CGPoint {
        guard degrees.isFinite, abs(degrees) > 0.05 else { return point }
        let rad = CGFloat(degrees * .pi / 180.0)
        let cosR = cos(rad)
        let sinR = sin(rad)
        let dx = point.x - center.x
        let dy = point.y - center.y
        return CGPoint(
            x: center.x + dx * cosR - dy * sinR,
            y: center.y + dx * sinR + dy * cosR
        )
    }

    /// Tests whether a world point lies inside a possibly rotated node rectangle.
    public static func containsPoint(_ worldPoint: CGPoint, in rect: CGRect, rotationDegrees: Double) -> Bool {
        let local = rotatedPoint(worldPoint, around: CGPoint(x: rect.midX, y: rect.midY), degrees: -rotationDegrees)
        return rect.contains(local)
    }

    public static func anchorPoint(
        for rect: CGRect,
        anchor: ConnectorAnchor,
        normalizedPoint: BoardPoint? = nil,
        towards other: CGRect,
        rotationDegrees: Double = 0,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false
    ) -> CGPoint {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if let normalizedPoint, normalizedPoint.x.isFinite, normalizedPoint.y.isFinite {
            var nx = max(0.0, min(1.0, normalizedPoint.x))
            var ny = max(0.0, min(1.0, normalizedPoint.y))
            if flipHorizontal { nx = 1.0 - nx }
            if flipVertical { ny = 1.0 - ny }
            let unrotated = CGPoint(
                x: rect.minX + rect.width * CGFloat(nx),
                y: rect.minY + rect.height * CGFloat(ny)
            )
            return rotatedPoint(unrotated, around: center, degrees: rotationDegrees)
        }
        let resolved: ConnectorAnchor
        if anchor == .auto {
            // Evaluate direction in local unrotated space when the node is rotated
            let otherLocal = rotatedPoint(CGPoint(x: other.midX, y: other.midY), around: center, degrees: -rotationDegrees)
            let dx = otherLocal.x - center.x
            let dy = otherLocal.y - center.y
            if abs(dx) >= abs(dy) {
                resolved = dx >= 0 ? .trailing : .leading
            } else {
                resolved = dy >= 0 ? .bottom : .top
            }
        } else {
            resolved = anchor
        }
        let unrotated: CGPoint = switch resolved {
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        case .leading: CGPoint(x: rect.minX, y: rect.midY)
        case .trailing: CGPoint(x: rect.maxX, y: rect.midY)
        case .auto: center
        }
        return rotatedPoint(unrotated, around: center, degrees: rotationDegrees)
    }

    public static func resolvePathPoints(
        fromRect: CGRect,
        fromAnchor: ConnectorAnchor,
        fromNormalizedPoint: BoardPoint? = nil,
        fromRotationDegrees: Double = 0,
        fromFlipHorizontal: Bool = false,
        fromFlipVertical: Bool = false,
        toRect: CGRect,
        toAnchor: ConnectorAnchor,
        toNormalizedPoint: BoardPoint? = nil,
        toRotationDegrees: Double = 0,
        toFlipHorizontal: Bool = false,
        toFlipVertical: Bool = false,
        style: ConnectorStyle
    ) -> (start: CGPoint, end: CGPoint, control1: CGPoint, control2: CGPoint) {
        let start = anchorPoint(
            for: fromRect,
            anchor: fromAnchor,
            normalizedPoint: fromNormalizedPoint,
            towards: toRect,
            rotationDegrees: fromRotationDegrees,
            flipHorizontal: fromFlipHorizontal,
            flipVertical: fromFlipVertical
        )
        let end = anchorPoint(
            for: toRect,
            anchor: toAnchor,
            normalizedPoint: toNormalizedPoint,
            towards: fromRect,
            rotationDegrees: toRotationDegrees,
            flipHorizontal: toFlipHorizontal,
            flipVertical: toFlipVertical
        )
        let dist = max(48, hypot(end.x - start.x, end.y - start.y) * 0.36)

        func normalOffset(
            rect: CGRect,
            point: CGPoint,
            rotationDegrees: Double,
            isPinpoint: Bool,
            otherPoint: CGPoint
        ) -> CGSize {
            if isPinpoint {
                let dx = otherPoint.x - point.x
                let dy = otherPoint.y - point.y
                let length = max(1, hypot(dx, dy))
                let pull = min(dist * 0.65, length * 0.35)
                return CGSize(width: (dx / length) * pull, height: (dy / length) * pull)
            }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let localPt = rotatedPoint(point, around: center, degrees: -rotationDegrees)
            let localDir: CGSize
            if abs(localPt.y - rect.minY) < 1.5 { localDir = CGSize(width: 0, height: -dist) }
            else if abs(localPt.y - rect.maxY) < 1.5 { localDir = CGSize(width: 0, height: dist) }
            else if abs(localPt.x - rect.minX) < 1.5 { localDir = CGSize(width: -dist, height: 0) }
            else if abs(localPt.x - rect.maxX) < 1.5 { localDir = CGSize(width: dist, height: 0) }
            else { return CGSize(width: (end.x - start.x) * 0.25, height: 0) }

            let rotatedTip = rotatedPoint(CGPoint(x: localDir.width, y: localDir.height), around: .zero, degrees: rotationDegrees)
            return CGSize(width: rotatedTip.x, height: rotatedTip.y)
        }

        let n1 = normalOffset(rect: fromRect, point: start, rotationDegrees: fromRotationDegrees, isPinpoint: fromNormalizedPoint != nil, otherPoint: end)
        let n2 = normalOffset(rect: toRect, point: end, rotationDegrees: toRotationDegrees, isPinpoint: toNormalizedPoint != nil, otherPoint: start)
        let c1 = CGPoint(x: start.x + n1.width, y: start.y + n1.height)
        let c2 = CGPoint(x: end.x + n2.width, y: end.y + n2.height)
        return (start, end, c1, c2)
    }

    public static func midpoint(start: CGPoint, end: CGPoint, c1: CGPoint, c2: CGPoint, style: ConnectorStyle) -> CGPoint {
        switch style {
        case .straight:
            return CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
        case .elbow:
            return CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
        case .curved:
            // Cubic Bezier at t = 0.5
            let x = 0.125 * start.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * end.x
            let y = 0.125 * start.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * end.y
            return CGPoint(x: x, y: y)
        }
    }

    public static func distanceFromPoint(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let lenSq = vx * vx + vy * vy
        guard lenSq > 1e-6 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * vx + (p.y - a.y) * vy) / lenSq))
        let projX = a.x + t * vx
        let projY = a.y + t * vy
        return hypot(p.x - projX, p.y - projY)
    }

    public static func distanceToConnector(
        point: CGPoint,
        start: CGPoint,
        end: CGPoint,
        c1: CGPoint,
        c2: CGPoint,
        style: ConnectorStyle
    ) -> CGFloat {
        switch style {
        case .straight:
            return distanceFromPoint(point, toSegment: start, end)
        case .elbow:
            let midX = (start.x + end.x) * 0.5
            let p1 = CGPoint(x: midX, y: start.y)
            let p2 = CGPoint(x: midX, y: end.y)
            return min(
                distanceFromPoint(point, toSegment: start, p1),
                min(distanceFromPoint(point, toSegment: p1, p2), distanceFromPoint(point, toSegment: p2, end))
            )
        case .curved:
            let steps = 20
            var prev = start
            var best = CGFloat.greatestFiniteMagnitude
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let mt = 1 - t
                let x = mt * mt * mt * start.x + 3 * mt * mt * t * c1.x + 3 * mt * t * t * c2.x + t * t * t * end.x
                let y = mt * mt * mt * start.y + 3 * mt * mt * t * c1.y + 3 * mt * t * t * c2.y + t * t * t * end.y
                let cur = CGPoint(x: x, y: y)
                best = min(best, distanceFromPoint(point, toSegment: prev, cur))
                prev = cur
            }
            return best
        }
    }
}
