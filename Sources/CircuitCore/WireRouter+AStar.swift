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

        var occupancy = Occupancy()
        for segment in existingSegments {
            occupancy.add(segment.a, segment.b, within: area)
        }

        if isClear(fallback, hard: hard + soft, horizontal: occupancy.horizontal, vertical: occupancy.vertical) {
            return fallback
        }

        return search(
            from: start, to: end, area: area, hard: hard, soft: soft, occupancy: occupancy,
            costs: SearchCosts(bend: 30, crossing: 8, overlap: 60, ownBody: 60),
            maxExpandedNodes: maxExpandedNodes
        ) ?? fallback
    }

    /// The grid cells wires already run through.
    struct Occupancy {
        var horizontal: Set<GridPoint> = []
        var vertical: Set<GridPoint> = []
        /// Ends and corners, where a passing wire would look joined.
        var vertices: Set<GridPoint> = []

        mutating func add(_ a: GridPoint, _ b: GridPoint, within area: RoutingObstacle) {
            if a.y == b.y {
                guard a.y >= area.minY, a.y <= area.maxY else { return }
                let low = max(min(a.x, b.x), area.minX)
                let high = min(max(a.x, b.x), area.maxX)
                if low <= high { for x in low...high { horizontal.insert(GridPoint(x: x, y: a.y)) } }
            } else if a.x == b.x {
                guard a.x >= area.minX, a.x <= area.maxX else { return }
                let low = max(min(a.y, b.y), area.minY)
                let high = min(max(a.y, b.y), area.maxY)
                if low <= high { for y in low...high { vertical.insert(GridPoint(x: a.x, y: y)) } }
            }
        }
    }

    struct SearchCosts {
        var bend: Int
        var crossing: Int
        /// Running along a wire that is already there.
        var overlap: Int
        /// Inside a body that holds an endpoint.
        var ownBody: Int
        /// Right beside a body.
        var clearance = 0
        /// Through another wire's end or corner, or turning on top of a wire.
        var vertex = 0
    }

    /// A* over grid cells and headings; `nil` when `end` is not reached within the node budget.
    static func search(
        from start: GridPoint,
        to end: GridPoint,
        area: RoutingObstacle,
        hard: [RoutingObstacle],
        soft: [RoutingObstacle],
        occupancy: Occupancy,
        costs: SearchCosts,
        maxExpandedNodes: Int,
        onExpanded: ((Int) -> Void)? = nil
    ) -> [GridPoint]? {
        let width = area.maxX - area.minX + 1
        let height = area.maxY - area.minY + 1
        guard area.contains(start), area.contains(end), width * height <= 1_000_000 else { return nil }

        // Bodies are painted once, so each step looks up its cell instead of every body.
        enum Ground: UInt8 { case open, beside, ownBody, blocked }
        var ground = [Ground](repeating: .open, count: width * height)
        func paint(_ box: RoutingObstacle, _ value: Ground, grow: Int = 0) {
            let lowX = max(box.minX - grow, area.minX), highX = min(box.maxX + grow, area.maxX)
            let lowY = max(box.minY - grow, area.minY), highY = min(box.maxY + grow, area.maxY)
            guard lowX <= highX, lowY <= highY else { return }
            for y in lowY...highY {
                for x in lowX...highX {
                    let index = (y - area.minY) * width + (x - area.minX)
                    if value.rawValue > ground[index].rawValue { ground[index] = value }
                }
            }
        }
        if costs.clearance > 0 { for box in hard { paint(box, .beside, grow: 1) } }
        for box in soft { paint(box, .ownBody) }
        for box in hard { paint(box, .blocked) }

        // East, south, west, north.
        let steps = [(1, 0), (0, 1), (-1, 0), (0, -1)]
        /// `heading` indexes `steps`; -1 at the start.
        func key(_ point: GridPoint, _ heading: Int) -> Int {
            ((point.y - area.minY) * width + (point.x - area.minX)) * 5 + heading + 1
        }
        func point(_ key: Int) -> GridPoint {
            let cell = key / 5
            return GridPoint(x: cell % width + area.minX, y: cell / width + area.minY)
        }
        func estimate(_ point: GridPoint) -> Int {
            point.manhattanDistance(to: end) * stepCost + (point.x != end.x && point.y != end.y ? costs.bend : 0)
        }

        var best = [Int](repeating: .max, count: width * height * 5)
        var parent = [Int](repeating: -1, count: width * height * 5)
        let origin = key(start, -1)
        best[origin] = 0
        var open = MinHeap<Int>()
        open.push(origin, priority: estimate(start), tie: estimate(start), cost: 0)
        var expanded = 0
        defer { onExpanded?(expanded) }

        while let (state, cost) = open.pop() {
            if cost > best[state] { continue }
            let here = point(state)
            let facing = state % 5 - 1
            if here == end {
                var path = [here]
                var cursor = state
                while parent[cursor] >= 0 {
                    cursor = parent[cursor]
                    path.append(point(cursor))
                }
                return simplified(path.reversed())
            }
            expanded += 1
            if expanded > maxExpandedNodes { break }

            for (heading, step) in steps.enumerated() {
                if facing >= 0 && heading == (facing + 2) % 4 { continue }
                let next = GridPoint(x: here.x + step.0, y: here.y + step.1)
                guard area.contains(next) else { continue }
                var price = stepCost
                if next != end {
                    switch ground[(next.y - area.minY) * width + (next.x - area.minX)] {
                    case .blocked: continue
                    case .ownBody: price += costs.ownBody
                    case .beside: price += costs.clearance
                    case .open: break
                    }
                    let alongX = step.1 == 0
                    if (alongX ? occupancy.horizontal : occupancy.vertical).contains(next) { price += costs.overlap }
                    if (alongX ? occupancy.vertical : occupancy.horizontal).contains(next) { price += costs.crossing }
                    if costs.vertex > 0 && occupancy.vertices.contains(next) { price += costs.vertex }
                }
                if facing >= 0 && heading != facing {
                    price += costs.bend
                    if costs.vertex > 0 && here != start
                        && (occupancy.horizontal.contains(here) || occupancy.vertical.contains(here)) {
                        price += costs.vertex / 2
                    }
                }
                let total = cost + price
                let neighbour = key(next, heading)
                if total < best[neighbour] {
                    best[neighbour] = total
                    parent[neighbour] = state
                    let remaining = estimate(next)
                    open.push(neighbour, priority: total + remaining, tie: remaining, cost: total)
                }
            }
        }
        return nil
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
