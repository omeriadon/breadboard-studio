import Foundation

/// An inclusive block of grid cells the auto-router should go around.
public struct RoutingObstacle: Hashable, Sendable {
    public var minX: Int
    public var minY: Int
    public var maxX: Int
    public var maxY: Int

    public init(minX: Int, minY: Int, maxX: Int, maxY: Int) {
        self.minX = min(minX, maxX)
        self.minY = min(minY, maxY)
        self.maxX = max(minX, maxX)
        self.maxY = max(minY, maxY)
    }

    public func contains(_ point: GridPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    func intersects(_ other: RoutingObstacle) -> Bool {
        minX <= other.maxX && other.minX <= maxX && minY <= other.maxY && other.minY <= maxY
    }
}

/// One straight piece of an existing wire.
public struct RoutingSegment: Hashable, Sendable {
    public var a: GridPoint
    public var b: GridPoint

    public init(a: GridPoint, b: GridPoint) {
        self.a = a
        self.b = b
    }
}

extension WireRouter {
    /// Upper bound on search states, which keeps a blocked search under about a millisecond.
    public static let defaultNodeBudget = 2_500

    private static let stepCost = 10
    private static let bendCost = 30
    private static let crossingCost = 8
    private static let overlapCost = 60
    /// Extra cost inside a body that holds an endpoint, so the route leaves it by the shortest way.
    private static let ownBodyCost = 60

    /// An orthogonal path from `start` to `end` that goes around `obstacles` with as few bends as
    /// it can. The plain Z/L route is returned when it is already clear, and also when no path is
    /// found within `maxExpandedNodes`.
    ///
    /// An obstacle containing an endpoint is expensive to cross rather than impassable.
    public static func routeAvoidingObstacles(
        from start: GridPoint,
        to end: GridPoint,
        obstacles: [RoutingObstacle],
        existingSegments: [RoutingSegment] = [],
        bounds: RoutingObstacle? = nil,
        maxExpandedNodes: Int = defaultNodeBudget
    ) -> [GridPoint] {
        let fallback = route(from: start, to: end, style: .orthogonal)
        guard start != end else { return fallback }

        let margin = 8
        let area = bounds ?? RoutingObstacle(
            minX: min(start.x, end.x) - margin, minY: min(start.y, end.y) - margin,
            maxX: max(start.x, end.x) + margin, maxY: max(start.y, end.y) + margin
        )
        var hard: [RoutingObstacle] = []
        var soft: [RoutingObstacle] = []
        for obstacle in obstacles where obstacle.intersects(area) {
            if obstacle.contains(start) || obstacle.contains(end) {
                soft.append(obstacle)
            } else {
                hard.append(obstacle)
            }
        }

        var horizontal: Set<GridPoint> = []
        var vertical: Set<GridPoint> = []
        for segment in existingSegments {
            if segment.a.y == segment.b.y {
                let low = max(min(segment.a.x, segment.b.x), area.minX)
                let high = min(max(segment.a.x, segment.b.x), area.maxX)
                if low <= high { for x in low...high { horizontal.insert(GridPoint(x: x, y: segment.a.y)) } }
            } else if segment.a.x == segment.b.x {
                let low = max(min(segment.a.y, segment.b.y), area.minY)
                let high = min(max(segment.a.y, segment.b.y), area.maxY)
                if low <= high { for y in low...high { vertical.insert(GridPoint(x: segment.a.x, y: y)) } }
            }
        }

        if isClear(fallback, hard: hard + soft, horizontal: horizontal, vertical: vertical) {
            return fallback
        }

        // East, south, west, north.
        let steps = [(1, 0), (0, 1), (-1, 0), (0, -1)]
        struct State: Hashable {
            var point: GridPoint
            /// Index into `steps`; -1 at the start.
            var heading: Int
        }
        func estimate(_ point: GridPoint) -> Int {
            point.manhattanDistance(to: end) * stepCost + (point.x != end.x && point.y != end.y ? bendCost : 0)
        }

        let origin = State(point: start, heading: -1)
        var best: [State: Int] = [origin: 0]
        var parent: [State: State] = [:]
        var open = MinHeap<State>()
        open.push(origin, priority: estimate(start), tie: estimate(start), cost: 0)
        var expanded = 0

        while let (state, cost) = open.pop() {
            if cost > best[state, default: .max] { continue }
            if state.point == end {
                var path = [state.point]
                var cursor = state
                while let previous = parent[cursor] {
                    path.append(previous.point)
                    cursor = previous
                }
                return simplified(path.reversed())
            }
            expanded += 1
            if expanded > maxExpandedNodes { break }

            for (heading, step) in steps.enumerated() {
                if state.heading >= 0 && heading == (state.heading + 2) % 4 { continue }
                let next = GridPoint(x: state.point.x + step.0, y: state.point.y + step.1)
                guard area.contains(next) else { continue }
                var price = stepCost
                if next != end {
                    if hard.contains(where: { $0.contains(next) }) { continue }
                    if soft.contains(where: { $0.contains(next) }) { price += ownBodyCost }
                    let alongX = step.1 == 0
                    if (alongX ? horizontal : vertical).contains(next) { price += overlapCost }
                    if (alongX ? vertical : horizontal).contains(next) { price += crossingCost }
                }
                if state.heading >= 0 && heading != state.heading { price += bendCost }
                let total = cost + price
                let neighbour = State(point: next, heading: heading)
                if total < best[neighbour, default: .max] {
                    best[neighbour] = total
                    parent[neighbour] = state
                    let remaining = estimate(next)
                    open.push(neighbour, priority: total + remaining, tie: remaining, cost: total)
                }
            }
        }
        return fallback
    }

    /// Whether every cell between the ends of `path` is free of bodies and not on top of a wire.
    private static func isClear(
        _ path: [GridPoint],
        hard: [RoutingObstacle],
        horizontal: Set<GridPoint>,
        vertical: Set<GridPoint>
    ) -> Bool {
        guard let first = path.first, let last = path.last else { return true }
        for (a, b) in zip(path, path.dropFirst()) {
            let dx = (b.x - a.x).signum(), dy = (b.y - a.y).signum()
            var point = a
            while point != b {
                point = GridPoint(x: point.x + dx, y: point.y + dy)
                if point == first || point == last { continue }
                if hard.contains(where: { $0.contains(point) }) { return false }
                if (dy == 0 ? horizontal : vertical).contains(point) { return false }
            }
        }
        return true
    }

    /// Removes repeated points and points in the middle of a straight run.
    public static func simplified(_ points: [GridPoint]) -> [GridPoint] {
        var result: [GridPoint] = []
        for point in points {
            if result.last == point { continue }
            while result.count >= 2 {
                let a = result[result.count - 2], b = result[result.count - 1]
                guard (a.x == b.x && b.x == point.x) || (a.y == b.y && b.y == point.y) else { break }
                result.removeLast()
            }
            if result.last != point { result.append(point) }
        }
        return result
    }
}

/// Binary heap ordered by priority, then tie-break, then insertion order (for stable routes).
private struct MinHeap<Element> {
    private struct Entry {
        var element: Element
        var priority: Int
        var tie: Int
        var order: Int
        var cost: Int

        func precedes(_ other: Entry) -> Bool {
            (priority, tie, order) < (other.priority, other.tie, other.order)
        }
    }

    private var entries: [Entry] = []
    private var count = 0

    mutating func push(_ element: Element, priority: Int, tie: Int, cost: Int) {
        count += 1
        entries.append(Entry(element: element, priority: priority, tie: tie, order: count, cost: cost))
        var child = entries.count - 1
        while child > 0 {
            let above = (child - 1) / 2
            guard entries[child].precedes(entries[above]) else { break }
            entries.swapAt(child, above)
            child = above
        }
    }

    mutating func pop() -> (Element, cost: Int)? {
        guard !entries.isEmpty else { return nil }
        entries.swapAt(0, entries.count - 1)
        let top = entries.removeLast()
        var parent = 0
        while true {
            var smallest = parent
            for child in [parent * 2 + 1, parent * 2 + 2] where child < entries.count {
                if entries[child].precedes(entries[smallest]) { smallest = child }
            }
            if smallest == parent { break }
            entries.swapAt(parent, smallest)
            parent = smallest
        }
        return (top.element, top.cost)
    }
}
