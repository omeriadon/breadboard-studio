import CircuitCore
import CoreGraphics
import Foundation

extension WireGeometry.Input {
    /// Stands for the wire being drawn; late in ID order, so it is the one that hops in a tie.
    static let previewID = UUID(uuid: (255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255))

    /// The drawn path of a wire not yet in the document, hopping over the ones that are.
    static func previewPath(
        points: [CGPoint], style: WireRoutingStyle, over existing: [WireGeometry.Input],
        appearance: WireAppearance, wireWidth: CGFloat
    ) -> WirePath? {
        let preview = WireGeometry.Input(id: previewID, points: points, style: style)
        return WireGeometry.paths(
            for: existing + [preview], crossing: appearance.crossing, corner: appearance.corner,
            hopRadius: WireGeometry.hopRadius(wireWidth: wireWidth)
        )[previewID]
    }
}

/// Wire routing and drawn paths for a whole document, shared by the Mac and iOS canvases.
extension CircuitDocument {
    // MARK: - Drawn paths

    /// Every wire's route before shaping. Wires inside a collapsed bus are drawn as the bus.
    public func wireGeometryInputs() -> [WireGeometry.Input] {
        let bundled = collapsedWireIDs
        return wires.compactMap { wire in
            guard !bundled.contains(wire.id),
                  let start = worldPosition(for: wire.start),
                  let end = worldPosition(for: wire.end) else { return nil }
            let points = WireRouter.route(from: start, to: end, style: wire.routingStyle, waypoints: wire.waypoints)
            return WireGeometry.Input(id: wire.id, points: points.map { $0.toCanvasPoint() }, style: wire.routingStyle)
        }
    }

    public func wirePaths(
        appearance: WireAppearance = WireAppearance(), wireWidth: CGFloat = 2.6
    ) -> [UUID: WirePath] {
        WireGeometryCache.shared.paths(for: wireGeometryInputs(), appearance: appearance, wireWidth: wireWidth)
    }

    // MARK: - Routing

    private static func cells(of bounds: CGRect) -> RoutingObstacle {
        let pitch = ComponentRenderer.pitch
        return RoutingObstacle(
            minX: Int((bounds.minX / pitch + 0.001).rounded(.down)),
            minY: Int((bounds.minY / pitch + 0.001).rounded(.down)),
            maxX: Int((bounds.maxX / pitch - 0.001).rounded(.up)),
            maxY: Int((bounds.maxY / pitch - 0.001).rounded(.up))
        )
    }

    /// Bodies, boards and wires, except the wires in `excluding`.
    public func routingField(excluding: Set<UUID> = []) -> RoutingField {
        var field = RoutingField()
        for component in components {
            guard let descriptor = descriptor(for: component.typeID) else { continue }
            field.obstacles.append(Self.cells(
                of: ComponentRenderer.componentWorldBounds(component: component, descriptor: descriptor)
            ))
        }
        field.boards = breadboards.map { board in
            RoutingObstacle(
                minX: board.position.x,
                minY: board.position.y,
                maxX: board.position.x + board.spec.gridSize.width - 1,
                maxY: board.position.y + board.spec.gridSize.height - 1
            )
        }
        let hidden = collapsedWireIDs.union(excluding)
        for wire in wires where !hidden.contains(wire.id) {
            guard let a = worldPosition(for: wire.start), let b = worldPosition(for: wire.end) else { continue }
            // A jumper arcs over the board, so only its two ends are in the way.
            if wire.routingStyle == .jumperCurved {
                field.wires += [[a], [b]]
            } else {
                field.wires.append(WireRouter.route(from: a, to: b, style: wire.routingStyle, waypoints: wire.waypoints))
            }
        }
        return field
    }

    /// The corners a new right-angled wire needs between two points; empty when the plain
    /// route between them is the one to draw.
    public static func routedInterior(
        from start: GridPoint, to end: GridPoint, mode: WireRoutingMode, field: RoutingField
    ) -> [GridPoint] {
        let path: [GridPoint]
        switch mode {
        case .direct:
            var obstacles = field.obstacles
            obstacles += field.boards.filter { !$0.contains(start) && !$0.contains(end) }
            let segments = field.wires.flatMap { wire -> [RoutingSegment] in
                // Wires fanning out from the same node are expected to share a stretch.
                guard let a = wire.first, let b = wire.last, a != start, a != end, b != start, b != end else { return [] }
                return zip(wire, wire.dropFirst()).map { RoutingSegment(a: $0, b: $1) }
            }
            path = WireRouter.routeAvoidingObstacles(
                from: start, to: end, obstacles: obstacles, existingSegments: segments
            )
        case .autoRoute:
            path = WireRouter.autoRoute(from: start, to: end, in: field)
        }
        if path == WireRouter.route(from: start, to: end, style: .orthogonal) { return [] }
        return Array(path.dropFirst().dropLast())
    }

    /// All the waypoints of a new wire through the corners the user placed.
    public func newWireWaypoints(
        from start: GridPoint, to end: GridPoint, through placed: [GridPoint],
        mode: WireRoutingMode, style: WireRoutingStyle, field: RoutingField? = nil
    ) -> [GridPoint] {
        guard style == .orthogonal else { return placed }
        let field = field ?? routingField()
        // Direct only routes the leg being drawn; Auto-Route routes them all.
        if mode == .direct {
            return placed + Self.routedInterior(from: placed.last ?? start, to: end, mode: mode, field: field)
        }
        var result: [GridPoint] = []
        var previous = start
        for point in placed + [end] {
            result += Self.routedInterior(from: previous, to: point, mode: mode, field: field)
            if point != end { result.append(point) }
            previous = point
        }
        return result
    }

    /// Re-routes right-angled wires neatly; `ids` empty means all of them. Nothing else moves.
    public mutating func tidyWires(_ ids: Set<UUID> = []) {
        let targets = wires.indices.compactMap { index -> (index: Int, start: GridPoint, end: GridPoint)? in
            let wire = wires[index]
            guard wire.routingStyle == .orthogonal, ids.isEmpty || ids.contains(wire.id),
                  !collapsedWireIDs.contains(wire.id),
                  let start = worldPosition(for: wire.start),
                  let end = worldPosition(for: wire.end), start != end else { return nil }
            return (index, start, end)
        }
        // Short wires take the inner lanes and longer ones go round them.
        let ordered = targets.sorted {
            let a = $0.start.manhattanDistance(to: $0.end), b = $1.start.manhattanDistance(to: $1.end)
            return a != b ? a < b : $0.index < $1.index
        }
        var field = routingField(excluding: Set(targets.map { wires[$0.index].id }))
        // Ends of wires still to be routed are spoken for: a route through one would look joined.
        field.wires += targets.flatMap { [[$0.start], [$0.end]] }
        for target in ordered {
            let interior = Self.routedInterior(from: target.start, to: target.end, mode: .autoRoute, field: field)
            wires[target.index].waypoints = interior
            field.wires.append(WireRouter.route(
                from: target.start, to: target.end, style: .orthogonal, waypoints: interior
            ))
        }
    }
}
