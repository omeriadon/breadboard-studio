import CoreGraphics
import Foundation

/// The area a selection drag covers, and how much of an item it has to cover to pick it up.
public struct SelectionRegion: Equatable, Sendable {
    public enum Shape: Equatable, Sendable {
        case rectangle(CGRect)
        /// A closed loop drawn by hand; the last point joins the first.
        case lasso([CGPoint])
    }

    public let shape: Shape
    /// Whether an item must lie wholly inside, rather than merely be touched.
    public let enclosing: Bool

    public init(shape: Shape, enclosing: Bool) {
        self.shape = shape
        self.enclosing = enclosing
    }

    /// The region of a drag through `points` under `rule`.
    public init(rule: BoxSelectionRule, points: [CGPoint]) {
        let first = points.first ?? .zero
        let last = points.last ?? .zero
        if rule == .lasso {
            self.init(shape: .lasso(points), enclosing: true)
        } else {
            let rect = CGRect(
                x: min(first.x, last.x), y: min(first.y, last.y),
                width: abs(last.x - first.x), height: abs(last.y - first.y)
            )
            self.init(shape: .rectangle(rect), enclosing: rule.needsEnclosure(leftward: last.x < first.x))
        }
    }

    /// The outline, corner by corner.
    public var outline: [CGPoint] {
        switch shape {
        case .rectangle(let rect):
            Self.corners(of: rect)
        case .lasso(let points):
            points
        }
    }

    public var bounds: CGRect {
        let points = outline
        let minX = points.map(\.x).min() ?? 0
        let minY = points.map(\.y).min() ?? 0
        return CGRect(
            x: minX, y: minY,
            width: (points.map(\.x).max() ?? 0) - minX,
            height: (points.map(\.y).max() ?? 0) - minY
        )
    }

    public func contains(_ point: CGPoint) -> Bool {
        switch shape {
        case .rectangle(let rect):
            return point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
        case .lasso(let points):
            guard points.count > 2 else { return false }
            var inside = false
            var previous = points[points.count - 1]
            for current in points {
                if (current.y > point.y) != (previous.y > point.y),
                   point.x < (previous.x - current.x) * (point.y - current.y) / (previous.y - current.y) + current.x {
                    inside.toggle()
                }
                previous = current
            }
            return inside
        }
    }

    /// Whether the region picks up an item that fills `rect`.
    public func picks(_ rect: CGRect) -> Bool {
        let corners = Self.corners(of: rect)
        if enclosing {
            return corners.allSatisfy(contains) && !crosses(corners, closed: true)
        }
        if corners.contains(where: contains) || crosses(corners, closed: true) { return true }
        // The region lies wholly inside the item.
        return outline.contains { point in
            point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
        }
    }

    /// Whether the region picks up a line made of `runs`.
    public func picks(runs: [[CGPoint]]) -> Bool {
        guard runs.contains(where: { !$0.isEmpty }) else { return false }
        if enclosing {
            return runs.allSatisfy { run in run.allSatisfy(contains) && !crosses(run, closed: false) }
        }
        return runs.contains { run in run.contains(where: contains) || crosses(run, closed: false) }
    }

    private static func corners(of rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY)
        ]
    }

    /// Whether any segment of `line` cuts the outline.
    private func crosses(_ line: [CGPoint], closed: Bool) -> Bool {
        let edges = outline
        guard edges.count > 1, line.count > 1 else { return false }
        let last = closed ? line.count : line.count - 1
        for index in 0..<last {
            let a = line[index]
            let b = line[(index + 1) % line.count]
            var previous = edges[edges.count - 1]
            for current in edges {
                if Self.segments(a, b, cross: previous, current) { return true }
                previous = current
            }
        }
        return false
    }

    /// Proper crossings only: touching at an end or running along an edge does not count.
    private static func segments(_ a: CGPoint, _ b: CGPoint, cross c: CGPoint, _ d: CGPoint) -> Bool {
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0
    }
}
