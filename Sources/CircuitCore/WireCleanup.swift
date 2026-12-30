import Foundation

/// Tidies wiring without changing what is connected, except that a loose wire end resting on
/// another wire is joined to it.
public enum WireCleanup {
    public struct Result: Sendable {
        public var wires: [Wire]
        /// Points where a wire was split so a loose end could join it.
        public var tJunctions: [GridPoint]
        /// Old wire ID to the wires that now carry its copper; empty for deleted wires.
        public var replacements: [UUID: [UUID]]
    }

    /// - Parameters:
    ///   - position: World position of an endpoint. Free junctions resolve on their own.
    ///   - anchored: Points holding a part, hole or net label, which must stay wire ends.
    ///   - scope: Limits changes to wires involving these IDs; `nil` cleans everything.
    public static func cleanWires(
        _ wires: [Wire],
        position: (PinEndpoint) -> GridPoint? = WireCleanup.junctionPosition,
        anchored: Set<GridPoint> = [],
        scope: Set<UUID>? = nil
    ) -> Result {
        var list = wires
        var scope = scope
        var replacements: [UUID: [UUID]] = [:]
        var tJunctions: [GridPoint] = []

        func inScope(_ ids: UUID...) -> Bool {
            scope.map { allowed in ids.contains(where: allowed.contains) } ?? true
        }
        func replace(_ old: UUID, with new: [UUID]) {
            for (key, value) in replacements where value.contains(old) {
                replacements[key] = value.flatMap { $0 == old ? new : [$0] }
            }
            replacements[old] = new
        }
        func path(_ wire: Wire) -> [GridPoint]? {
            guard let a = position(wire.start), let b = position(wire.end) else { return nil }
            return WireRouter.route(from: a, to: b, style: wire.routingStyle, waypoints: wire.waypoints)
        }

        // 1. Zero-length wires, then duplicates of the same two ends along the same path.
        var seen: [[GridPoint]] = []
        list.removeAll { wire in
            let points = path(wire)
            let empty = wire.start == wire.end && wire.waypoints.isEmpty
                || points.map { Set($0).count == 1 } == true
            var duplicate = false
            if let points, !empty {
                let simple = WireRouter.simplified(points)
                duplicate = seen.contains(simple) || seen.contains(simple.reversed())
                if !duplicate { seen.append(simple) }
            }
            guard (empty || duplicate), inScope(wire.id) else { return false }
            replace(wire.id, with: [])
            return true
        }

        // 2. Redundant waypoints.
        for index in list.indices where list[index].routingStyle == .orthogonal && inScope(list[index].id) {
            guard !list[index].waypoints.isEmpty, let points = path(list[index]) else { continue }
            let interior = Array(WireRouter.simplified(points).dropFirst().dropLast())
            // Dropping every corner is only safe if the default route then draws the same path.
            var trial = list[index]
            trial.waypoints = interior
            if path(trial).map(WireRouter.simplified) == WireRouter.simplified(points) {
                list[index] = trial
            }
        }

        // 3. T-junctions: a loose junction in the middle of another wire joins it.
        var index = 0
        while index < list.count {
            let wire = list[index]
            index += 1
            // In a scoped pass only the scoped wires' own ends may make a new connection.
            guard inScope(wire.id) else { continue }
            for end in [wire.start, wire.end] {
                guard case .gridJunction(let point) = end else { continue }
                // A junction that other wires already end on there is connected.
                guard let targetIndex = list.firstIndex(where: { other in
                    other.id != wire.id && other.routingStyle != .jumperCurved
                        && position(other.start) != point && position(other.end) != point
                        && path(other).map { onInterior(point, of: $0) } == true
                }), let points = path(list[targetIndex]) else { continue }

                let target = list[targetIndex]
                let (before, after) = split(WireRouter.simplified(points), at: point)
                var first = target
                first.id = UUID()
                first.end = end
                first.waypoints = Array(before.dropFirst().dropLast())
                var second = target
                second.id = UUID()
                second.start = end
                second.waypoints = Array(after.dropFirst().dropLast())
                second.label = ""
                list.replaceSubrange(targetIndex...targetIndex, with: [first, second])
                replace(target.id, with: [first.id, second.id])
                if scope?.contains(target.id) == true { scope?.formUnion([first.id, second.id]) }
                tJunctions.append(point)
                if targetIndex < index { index += 1 }
            }
        }

        // 4. Two wires meeting end to end at an otherwise bare junction become one.
        var merged = true
        while merged {
            merged = false
            var ends: [GridPoint: [Int]] = [:]
            for (i, wire) in list.enumerated() {
                for end in [wire.start, wire.end] {
                    if let point = position(end) { ends[point, default: []].append(i) }
                }
            }
            for i in list.indices {
                for end in [list[i].start, list[i].end] {
                    guard case .gridJunction(let point) = end, !anchored.contains(point),
                          let users = ends[point], users.count == 2, users[0] != users[1] else { continue }
                    let a = list[users[0]], b = list[users[1]]
                    guard inScope(a.id, b.id),
                          a.color == b.color, a.routingStyle == b.routingStyle,
                          a.routingStyle != .jumperCurved,
                          a.label.isEmpty || b.label.isEmpty,
                          a.start == end || a.end == end, b.start == end || b.end == end,
                          var head = path(a), var tail = path(b) else { continue }
                    let headFlipped = a.start == end
                    let tailFlipped = b.end == end
                    if headFlipped { head.reverse() }
                    if tailFlipped { tail.reverse() }
                    // A straight wire cannot bend, so only collinear runs merge.
                    let joined = WireRouter.simplified(head + tail)
                    if a.routingStyle == .straight && joined.count > 2 { continue }

                    var result = a
                    result.start = headFlipped ? a.end : a.start
                    result.end = tailFlipped ? b.start : b.end
                    result.label = a.label.isEmpty ? b.label : a.label
                    result.waypoints = Array(joined.dropFirst().dropLast())
                    if result.start == result.end { continue }
                    list[users[0]] = result
                    list.remove(at: users[1])
                    replace(b.id, with: [a.id])
                    scope?.insert(a.id)
                    merged = true
                    break
                }
                if merged { break }
            }
        }

        return Result(wires: list, tJunctions: tJunctions, replacements: replacements)
    }

    public static func junctionPosition(_ endpoint: PinEndpoint) -> GridPoint? {
        if case .gridJunction(let point) = endpoint { return point }
        return nil
    }

    /// Whether `point` lies on the orthogonal path, away from its two ends.
    static func onInterior(_ point: GridPoint, of path: [GridPoint]) -> Bool {
        guard point != path.first, point != path.last else { return false }
        return zip(path, path.dropFirst()).contains { segment($0, $1, contains: point) }
    }

    private static func segment(_ a: GridPoint, _ b: GridPoint, contains p: GridPoint) -> Bool {
        (a.x == b.x && p.x == a.x && p.y >= min(a.y, b.y) && p.y <= max(a.y, b.y))
            || (a.y == b.y && p.y == a.y && p.x >= min(a.x, b.x) && p.x <= max(a.x, b.x))
    }

    private static func split(_ path: [GridPoint], at point: GridPoint) -> ([GridPoint], [GridPoint]) {
        for i in 0..<max(0, path.count - 1) where segment(path[i], path[i + 1], contains: point) {
            let before = Array(path[...i]) + (path[i] == point ? [] : [point])
            let after = [point] + Array(path[(i + 1)...]).drop { $0 == point }
            return (before, after)
        }
        return (path, [point])
    }
}

extension CircuitDocument {
    /// Runs `WireCleanup` against this document and keeps buses pointing at the surviving wires.
    @discardableResult
    public mutating func cleanUpWires(scope: Set<UUID>? = nil, catalog: ComponentCatalog = .shared) -> WireCleanup.Result {
        var anchored = Set(netLabels.map(\.position))
        for component in components {
            guard let descriptor = descriptor(for: component.typeID, catalog: catalog) else { continue }
            anchored.formUnion(descriptor.pins.map { component.worldPosition(for: $0) })
        }
        for wire in wires {
            for end in [wire.start, wire.end] {
                guard case .gridJunction(let point) = end,
                      breadboards.contains(where: { $0.hole(atWorldPoint: point) != nil }) else { continue }
                anchored.insert(point)
            }
        }
        let result = WireCleanup.cleanWires(
            wires,
            position: { worldPosition(for: $0, catalog: catalog) },
            anchored: anchored,
            scope: scope
        )
        wires = result.wires
        applyWireReplacements(result.replacements)
        return result
    }
}
