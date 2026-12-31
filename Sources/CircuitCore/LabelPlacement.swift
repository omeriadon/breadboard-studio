import CircuitCore
import Foundation
import CoreGraphics

/// Which side of its part a reference / value block sits on.
public enum LabelSide: CaseIterable, Hashable, Sendable {
    case above, below, right, left
}

/// Picks a side for each part label so it covers neither parts nor other labels.
///
/// One pass in document order over a spatial hash, so it stays cheap on large circuits. A previous
/// choice is kept for as long as it is free, so labels do not hop about while something is dragged.
public enum LabelPlacer {
    public struct Item {
        public let id: UUID
        /// The part's body.
        public let bounds: CGRect
        /// The size of its text block.
        public let size: CGSize

        public init(id: UUID, bounds: CGRect, size: CGSize) {
            self.id = id
            self.bounds = bounds
            self.size = size
        }
    }

    /// The text block for `size` on `side` of a part occupying `bounds`.
    public static func rect(side: LabelSide, bounds: CGRect, size: CGSize) -> CGRect {
        // Sideways blocks clear the pin numbers beside the leads.
        let sideGap: CGFloat = 22
        // Above and below clear the selection outline and the pin pads on the part's edge.
        let gap: CGFloat = 6
        let origin: CGPoint
        switch side {
        case .above: origin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.minY - gap - size.height)
        case .below: origin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY + gap)
        case .right: origin = CGPoint(x: bounds.maxX + sideGap, y: bounds.midY - size.height / 2)
        case .left: origin = CGPoint(x: bounds.minX - sideGap - size.width, y: bounds.midY - size.height / 2)
        }
        return CGRect(origin: origin, size: size)
    }

    public static func sides(
        for items: [Item], obstacles: [CGRect], previous: [UUID: LabelSide] = [:]
    ) -> [UUID: LabelSide] {
        var grid = RectGrid()
        for obstacle in obstacles { grid.insert(obstacle) }
        for item in items { grid.insert(item.bounds) }

        var result: [UUID: LabelSide] = [:]
        result.reserveCapacity(items.count)
        for item in items {
            func candidate(_ side: LabelSide) -> CGRect {
                // Touching is fine; only real overlap counts.
                rect(side: side, bounds: item.bounds, size: item.size).insetBy(dx: 0.5, dy: 0.5)
            }
            var order = LabelSide.allCases
            if let kept = previous[item.id] { order.insert(kept, at: 0) }
            let side = order.first { !grid.intersects(candidate($0)) }
                // Everything collides: take the side that hides the least.
                ?? order.min { grid.overlapArea(candidate($0)) < grid.overlapArea(candidate($1)) }
                ?? .above
            result[item.id] = side
            grid.insert(rect(side: side, bounds: item.bounds, size: item.size))
        }
        return result
    }

    /// Picks one of each item's candidate rectangles, earlier ones preferred, so that no label
    /// covers an obstacle, another label or another item's body. `nil` when none is free.
    /// An item's own body does not block it: callers only offer inside positions that are safe.
    public static func free(
        _ items: [(body: CGRect, candidates: [CGRect])], obstacles: [CGRect]
    ) -> [CGRect?] {
        var grid = RectGrid()
        for item in items { grid.insert(item.body) }
        for obstacle in obstacles { grid.insert(obstacle) }
        return items.enumerated().map { index, item in
            let choice = item.candidates.first { !grid.intersects($0.insetBy(dx: 0.5, dy: 0.5), excluding: index) }
            if let choice { grid.insert(choice) }
            return choice
        }
    }

    private struct RectGrid {
        private static let cell: CGFloat = 96
        private var rects: [CGRect] = []
        private var cells: [SIMD2<Int32>: [Int]] = [:]

        private func keys(_ rect: CGRect) -> [SIMD2<Int32>] {
            guard !rect.isNull, !rect.isInfinite else { return [] }
            let x = Int32((rect.minX / Self.cell).rounded(.down))...Int32((rect.maxX / Self.cell).rounded(.down))
            let y = Int32((rect.minY / Self.cell).rounded(.down))...Int32((rect.maxY / Self.cell).rounded(.down))
            return x.flatMap { column in y.map { SIMD2(column, $0) } }
        }

        mutating func insert(_ rect: CGRect) {
            rects.append(rect)
            for key in keys(rect) { cells[key, default: []].append(rects.count - 1) }
        }

        func intersects(_ rect: CGRect) -> Bool {
            keys(rect).contains { key in cells[key]?.contains { rects[$0].intersects(rect) } ?? false }
        }

        /// Whether anything but the rectangle inserted at position `excluded` covers `rect`.
        func intersects(_ rect: CGRect, excluding excluded: Int) -> Bool {
            keys(rect).contains { key in
                cells[key]?.contains { $0 != excluded && rects[$0].intersects(rect) } ?? false
            }
        }

        func overlapArea(_ rect: CGRect) -> CGFloat {
            var seen = Set<Int>()
            return keys(rect).reduce(0) { total, key in
                (cells[key] ?? []).reduce(total) { sum, index in
                    let overlap = rects[index].intersection(rect)
                    guard !overlap.isNull, seen.insert(index).inserted else { return sum }
                    return sum + overlap.width * overlap.height
                }
            }
        }
    }
}
