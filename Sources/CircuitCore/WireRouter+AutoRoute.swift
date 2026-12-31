import Foundation

/// What a new wire has to keep clear of: bodies, and the wires already drawn.
public struct RoutingField: Sendable {
    public var obstacles: [RoutingObstacle]
    /// Breadboards, which are only in the way of wires that do not connect to them.
    public var boards: [RoutingObstacle]
    /// Grid paths of the orthogonal and straight wires.
    public var wires: [[GridPoint]]

    public init(obstacles: [RoutingObstacle] = [], boards: [RoutingObstacle] = [], wires: [[GridPoint]] = []) {
        self.boards = boards
        self.obstacles = obstacles
        self.wires = wires
    }
}

extension WireRouter {
    public static let autoRouteNodeBudget = 20_000

    /// A neat orthogonal path: few bends, a square off bodies where there is room, and on its own
    /// grid line beside parallel wires rather than on top of them, so bundles space evenly.
    /// Falls back to the plain route when nothing is found within the budget.
    public static func autoRoute(
        from start: GridPoint,
        to end: GridPoint,
        in field: RoutingField,
        maxExpandedNodes: Int = autoRouteNodeBudget,
        onExpanded: ((Int) -> Void)? = nil
    ) -> [GridPoint] {
        let fallback = route(from: start, to: end, style: .orthogonal)
        guard start != end else { return fallback }

        let margin = 12
        let area = RoutingObstacle(
            minX: min(start.x, end.x) - margin, minY: min(start.y, end.y) - margin,
            maxX: max(start.x, end.x) + margin, maxY: max(start.y, end.y) + margin
        )
        var hard: [RoutingObstacle] = []
        var soft: [RoutingObstacle] = []
        for obstacle in field.obstacles where obstacle.intersects(area) {
            if obstacle.contains(start) || obstacle.contains(end) {
                soft.append(obstacle)
            } else {
                hard.append(obstacle)
            }
        }
        hard += field.boards.filter { $0.intersects(area) && !$0.contains(start) && !$0.contains(end) }

        var occupancy = Occupancy()
        for wire in field.wires {
            // Wires fanning out from the same node are expected to share a stretch.
            guard let first = wire.first, let last = wire.last,
                  first != start, first != end, last != start, last != end else { continue }
            for (a, b) in zip(wire, wire.dropFirst()) {
                occupancy.add(a, b, within: area)
            }
            for point in wire where area.contains(point) {
                occupancy.vertices.insert(point)
            }
        }

        return search(
            from: start, to: end, area: area, hard: hard, soft: soft, occupancy: occupancy,
            costs: SearchCosts(bend: 22, crossing: 12, overlap: 200, ownBody: 60, clearance: 6, vertex: 80),
            maxExpandedNodes: maxExpandedNodes,
            onExpanded: onExpanded
        ) ?? fallback
    }
}
