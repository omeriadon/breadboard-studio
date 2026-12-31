import CircuitCore
import Foundation

/// Turns a stored document into its schematic.
struct SchematicBuilder {
    private let source: CircuitDocument
    private let circuit: SchematicCircuit
    private let catalog: ComponentCatalog

    private var components: [ComponentInstance] = []
    private var bodies: [SchematicRect] = []
    private var router: SchematicRouter!

    private var wires: [Wire] = []
    private var labels: [NetLabel] = []
    private var wireNets: [UUID: Int] = [:]
    private var labelPins: [UUID: SchematicPin] = [:]
    private var labelHomes: [UUID: GridPoint] = [:]
    private var pointNets: [GridPoint: Int] = [:]
    private var routeKeys: [UUID: String] = [:]

    /// A place a net's wires meet: one of its pins, or a junction.
    private enum Node: Hashable {
        case pin(SchematicPin)
        case point(GridPoint)
    }

    private struct Segment {
        let net: Int
        var start: Node
        var end: Node
        var path: [GridPoint]
    }

    private var segments: [Segment] = []
    /// Nodes where a symbol or name is attached.
    private var symbolNodes: [Set<Node>] = []
    private var namedPins: Set<SchematicPin> = []

    init(source: CircuitDocument, catalog: ComponentCatalog) {
        self.source = source
        self.catalog = catalog
        circuit = SchematicCircuit(document: source, catalog: catalog)
    }

    // MARK: - Build

    mutating func build(into sheet: inout SchematicSheet) {
        placeParts()
        prepareRouter()
        symbolNodes = circuit.nets.map { _ in [] }
        wireGrounds()
        addSymbols()
        connectNets()

        let (viewWires, sides, stored, nets_, keys) = makeWires()
        wireNets = nets_
        routeKeys = keys
        var view = source
        view.breadboards = []
        view.pcbBoards = []
        view.pcbTraces = []
        view.pcbVias = []
        view.pcbFootprints = []
        view.wireBuses = []
        view.components = components
        view.wires = viewWires
        view.netLabels = labels + looseNetLabels()
        view.labels = noteLabels()

        var nets: [[SchematicPin]] = circuit.nets.map { net in net.pins.map { circuit.pin($0.part, $0.pin) } }
        // Ground parts' pins belong to the ground net too.
        for (index, part) in circuit.parts.enumerated() where part.isGround {
            for (pin, net) in circuit.netOfPin[index].enumerated() {
                if let net { nets[net].append(circuit.pin(index, pin)) }
            }
        }
        sheet.adopt(
            document: view, nets: nets, wireNets: wireNets, wireSides: sides, labelPins: labelPins,
            labelHomes: labelHomes, pointNets: pointNets, storedWires: stored, routeKeys: routeKeys
        )
    }

    private mutating func placeParts() {
        var fixed: [Int: SchematicPose] = [:]
        for (index, part) in circuit.parts.enumerated() {
            let component = part.component
            guard let position = component.schematicPosition else { continue }
            fixed[index] = SchematicPose(
                position: position,
                rotation: component.schematicRotation ?? component.rotation,
                flippedHorizontal: component.schematicFlippedHorizontal ?? component.flippedHorizontal,
                flippedVertical: component.schematicFlippedVertical ?? component.flippedVertical
            )
        }
        let poses = SchematicPlacer(circuit: circuit).place(fixed: fixed)
        var placed: [UUID: ComponentInstance] = [:]
        for (index, part) in circuit.parts.enumerated() {
            var component = poses[index].placed(part.component)
            component.labelOffset = component.schematicLabelOffset
            component.isSchematicSymbol = true
            placed[component.id] = component
        }
        components = source.components.map { placed[$0.id] ?? $0 }
    }

    private func component(_ part: Int) -> ComponentInstance {
        // `components` follows the document; `parts` leaves out unknown types.
        let id = circuit.parts[part].component.id
        return components.first { $0.id == id }!
    }

    private var pinPoints: [[GridPoint]] = []

    private mutating func prepareRouter() {
        var rects: [SchematicRect] = []
        var area: SchematicRect?
        let byID = Dictionary(components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        pinPoints = []
        for part in circuit.parts {
            let placed = byID[part.component.id]!
            let rect = SchematicPlacer.bodyRect(placed, part.descriptor)
            rects.append(rect)
            pinPoints.append(part.descriptor.pins.map { placed.worldPosition(for: $0) })
            area = area?.union(rect) ?? rect
        }
        for wire in source.schematicRoutes.values.joined() {
            area = area?.union(SchematicRect(minX: wire.x, minY: wire.y, maxX: wire.x, maxY: wire.y))
        }
        var bounds = area ?? SchematicRect(minX: 0, minY: 0, maxX: 1, maxY: 1)
        bounds = SchematicRect(minX: bounds.minX - 10, minY: bounds.minY - 10, maxX: bounds.maxX + 10, maxY: bounds.maxY + 10)
        bodies = rects
        router = SchematicRouter(area: bounds)
        for (index, rect) in rects.enumerated() {
            let part = circuit.parts[index]
            // A two-pin symbol is thin: only the line between its pins is in the way.
            let pins = pinPoints.isEmpty ? [] : pinPoints[index]
            let thin = part.descriptor.pins.count == 2 && (pins[0].x == pins[1].x || pins[0].y == pins[1].y)
            router.block(thin ? SchematicRect(
                minX: min(pins[0].x, pins[1].x), minY: min(pins[0].y, pins[1].y),
                maxX: max(pins[0].x, pins[1].x), maxY: max(pins[0].y, pins[1].y)
            ) : part.isGround
                // A wire may arrive at a ground symbol from the side.
                ? SchematicRect(minX: rect.minX, minY: rect.minY + 1, maxX: rect.maxX, maxY: rect.maxY)
                : rect)
            // Wires prefer not to pass where names and values go: beside an upright part, else above.
            let middle = (rect.minX + rect.maxX) / 2
            let half = max(2, part.component.label.count / 2 + 1)
            if thin && pins[0].x == pins[1].x {
                router.discourage(SchematicRect(minX: rect.maxX + 1, minY: (rect.minY + rect.maxY) / 2, maxX: rect.maxX + 3, maxY: (rect.minY + rect.maxY) / 2), by: 9)
            } else {
                let above = thin ? pins[0].y - 1 : rect.minY - 1
                router.discourage(SchematicRect(minX: middle - half, minY: above, maxX: middle + half, maxY: above), by: 9)
            }
            router.discourage(SchematicRect(minX: rect.minX - 1, minY: rect.minY - 1, maxX: rect.maxX + 1, maxY: rect.maxY + 1), by: 3)
        }
        for (index, points) in pinPoints.enumerated() {
            for (pin, point) in points.enumerated() {
                router.addPin(at: point, net: circuit.netOfPin[index][pin] ?? Int.max)
            }
        }
        // The first cell out of every joined pin is spoken for, so symbols keep clear of it.
        for (index, points) in pinPoints.enumerated() {
            for (pin, point) in points.enumerated() {
                guard let net = circuit.netOfPin[index][pin] else { continue }
                let (dx, dy) = SchematicRouter.moves[outward(index, pin)]
                router.reserve(point + GridPoint(x: dx, y: dy), net: net, horizontal: dx != 0)
            }
        }
    }

    private func outward(_ part: Int, _ pin: Int) -> Int {
        switch SchematicPlacer.side(of: pinPoints[part][pin], in: bodies[part]) {
        case .right: return 0
        case .down: return 1
        case .left: return 2
        case .up: return 3
        }
    }

    // MARK: - Ground parts

    private mutating func wireGrounds() {
        for (index, part) in circuit.parts.enumerated() where part.isGround {
            guard let net = circuit.netOfPin[index].first ?? nil else { continue }
            let point = pinPoints[index][0]
            let candidates = circuit.nets[net].pins
                .filter { !namedPins.contains(circuit.pin($0.part, $0.pin)) }
                .sorted { pinPoints[$0.part][$0.pin].manhattanDistance(to: point) < pinPoints[$1.part][$1.pin].manhattanDistance(to: point) }
            let node = Node.pin(circuit.pin(index, 0))
            symbolNodes[net].insert(node)
            pointNets[point] = net
            guard let nearest = candidates.first else { continue }
            let start = pinPoints[nearest.part][nearest.pin]
            guard start.manhattanDistance(to: point) <= 8,
                  let route = router.route(from: start, preferring: outward(nearest.part, nearest.pin), to: [point], net: net) else { continue }
            namedPins.insert(circuit.pin(nearest.part, nearest.pin))
            router.occupy(route.path, net: net)
            segments.append(Segment(net: net, start: .pin(circuit.pin(nearest.part, nearest.pin)), end: node, path: route.path))
        }
    }

    // MARK: - Symbols and names

    private mutating func addSymbols() {
        var storedNames = circuit.nets.map(\.labelIDs)
        for (index, net) in circuit.nets.enumerated() where net.usesSymbols {
            if net.kind != .signal { bus(net: index, ids: &storedNames[index]) }
            for (part, pin) in net.pins where !namedPins.contains(circuit.pin(part, pin)) {
                var stored: UUID?
                if !storedNames[index].isEmpty { stored = storedNames[index].removeFirst() }
                addSymbol(part: part, pin: pin, net: index, id: stored)
            }
        }
    }

    /// Neighbouring pins of one part on the same rail share a bar and a single symbol.
    private mutating func bus(net index: Int, ids: inout [UUID]) {
        let net = circuit.nets[index]
        var groups: [[(part: Int, pin: Int)]] = []
        for side in [0, 2] {
            for part in Set(net.pins.map(\.part)).sorted() {
                let pins = net.pins.filter {
                    $0.part == part && outward(part, $0.pin) == side && !namedPins.contains(circuit.pin(part, $0.pin))
                }.sorted { pinPoints[part][$0.pin].y < pinPoints[part][$1.pin].y }
                var run: [(part: Int, pin: Int)] = []
                for entry in pins {
                    if let last = run.last {
                        // Another net's pin between them would be run over.
                        let low = pinPoints[part][last.pin].y, high = pinPoints[part][entry.pin].y
                        let blocked = pinPoints[part].indices.contains { other in
                            let point = pinPoints[part][other]
                            return outward(part, other) == side && point.y > low && point.y < high
                                && circuit.netOfPin[part][other] != nil && circuit.netOfPin[part][other] != index
                        }
                        if blocked || high - low > 3 {
                            groups.append(run)
                            run = []
                        }
                    }
                    run.append(entry)
                }
                groups.append(run)
            }
        }
        for group in groups where group.count > 1 {
            // The symbol hangs off the lowest pin for ground, the highest for a supply.
            let ordered = net.kind == .ground ? Array(group.reversed()) : group
            let part = ordered[0].part
            let (dx, _) = SchematicRouter.moves[outward(part, ordered[0].pin)]
            func elbow(_ pin: Int) -> GridPoint { pinPoints[part][pin] + GridPoint(x: dx, y: 0) }
            let head = circuit.pin(part, ordered[0].pin)
            var id: UUID?
            if !ids.isEmpty { id = ids.removeFirst() }
            // Another net on the next row would run into the symbol, so it stands further out.
            let toward = net.kind == .ground ? 1 : -1
            let crowded = pinPoints[part].indices.contains { other in
                outward(part, other) == outward(part, ordered[0].pin)
                    && pinPoints[part][other].y == pinPoints[part][ordered[0].pin].y + toward
                    && circuit.netOfPin[part][other] != nil && circuit.netOfPin[part][other] != index
            }
            let symbol = pinPoints[part][ordered[0].pin] + GridPoint(x: dx * (crowded ? 3 : 1), y: toward)
            addSymbol(part: part, pin: ordered[0].pin, net: index, id: id, at: symbol)
            var previous = Node.pin(head)
            var previousPoint = pinPoints[part][ordered[0].pin]
            var lastElbow = elbow(ordered[0].pin)
            for (offset, entry) in ordered.enumerated().dropFirst() {
                let identity = circuit.pin(part, entry.pin)
                namedPins.insert(identity)
                let point = elbow(entry.pin)
                let isLast = offset == ordered.count - 1
                let node: Node = isLast ? .pin(identity) : .point(point)
                var path = [previousPoint]
                if previousPoint != lastElbow { path.append(lastElbow) }
                path.append(point)
                if isLast { path.append(pinPoints[part][entry.pin]) }
                router.occupy(path, net: index)
                segments.append(Segment(net: index, start: previous, end: node, path: path))
                if !isLast {
                    pointNets[point] = index
                    let tail = [point, pinPoints[part][entry.pin]]
                    router.occupy(tail, net: index)
                    segments.append(Segment(net: index, start: node, end: .pin(identity), path: tail))
                }
                previous = node
                previousPoint = point
                lastElbow = point
            }
        }
    }

    /// Puts a supply symbol, ground symbol or name on a short stub from a pin.
    private mutating func addSymbol(part: Int, pin: Int, net index: Int, id: UUID?, at fixed: GridPoint? = nil) {
        let net = circuit.nets[index]
        let identity = circuit.pin(part, pin)
        namedPins.insert(identity)
        let start = pinPoints[part][pin]
        let side = outward(part, pin)
        let name = net.name ?? "?"
        let width = SchematicPlacer.flagWidth(name)

        var label = NetLabel(
            id: id ?? Self.identifier("name", identity.key), name: name, position: start,
            isGlobalPower: net.kind == .supply, style: net.kind == .ground ? .ground : net.kind == .supply ? .globalPower : .local
        )
        label.drawsAsSymbol = true

        // Stub ends to try, each with the way the symbol then faces.
        var choices: [(dot: GridPoint, asFlag: Bool, left: Bool)] = []
        let (dx, dy) = SchematicRouter.moves[side]
        func out(_ n: Int) -> GridPoint { start + GridPoint(x: dx * n, y: dy * n) }
        switch (net.kind, side) {
        case (.ground, 1), (.supply, 3):
            choices = [(out(1), false, false), (out(2), false, false)]
        case (.ground, 0), (.ground, 2), (.supply, 0), (.supply, 2):
            // Pin names written outside the body need clearing first.
            let near = circuit.parts[part].descriptor.pins.count == 3 ? 2 : 1
            choices = [(out(near), false, false), (out(near + 1), false, false), (out(near + 2), false, false),
                       (out(1), true, side == 2), (out(2), true, side == 2)]
        case (.signal, 0), (.signal, 2):
            choices = [(out(1), true, side == 2), (out(2), true, side == 2), (out(3), true, side == 2)]
        default:
            choices = [(out(1), true, false), (out(1), true, true), (out(2), true, false), (out(2), true, true)]
        }

        if let fixed { choices = [(fixed, false, false)] }
        var picked = choices.first { choice in
            let dot = choice.dot
            let area: SchematicRect
            if choice.asFlag {
                area = choice.left
                    ? SchematicRect(minX: dot.x - width, minY: dot.y, maxX: dot.x, maxY: dot.y)
                    : SchematicRect(minX: dot.x, minY: dot.y, maxX: dot.x + width, maxY: dot.y)
            } else if net.kind == .ground {
                area = SchematicRect(minX: dot.x, minY: dot.y, maxX: dot.x, maxY: dot.y + 1)
            } else {
                area = SchematicRect(minX: dot.x, minY: dot.y - 1, maxX: dot.x, maxY: dot.y)
            }
            return router.isFree(area, net: index)
        } ?? choices[0]

        label.drawsAsFlag = picked.asFlag
        label.pointsLeft = picked.left
        labelHomes[label.id] = picked.dot
        if let offset = source.schematicPositions[Self.labelKey(identity)] {
            picked.dot = picked.dot + offset
        }
        label.position = picked.dot

        let path: [GridPoint]
        if let route = router.route(from: start, preferring: side, to: [picked.dot], net: index) {
            path = route.path
        } else {
            path = [start, GridPoint(x: picked.dot.x, y: start.y), picked.dot]
        }
        router.occupy(path, net: index)
        // Keep later wires off the symbol itself.
        let dot = picked.dot
        if picked.asFlag {
            router.block(picked.left
                ? SchematicRect(minX: dot.x - width, minY: dot.y, maxX: dot.x - 1, maxY: dot.y)
                : SchematicRect(minX: dot.x + 1, minY: dot.y, maxX: dot.x + width, maxY: dot.y))
        } else if net.kind == .ground {
            router.block(SchematicRect(minX: dot.x, minY: dot.y + 1, maxX: dot.x, maxY: dot.y + 1))
        } else {
            router.block(SchematicRect(minX: dot.x, minY: dot.y - 1, maxX: dot.x, maxY: dot.y - 1))
        }
        labels.append(label)
        labelPins[label.id] = identity
        pointNets[label.position] = index
        symbolNodes[index].insert(.point(label.position))
        segments.append(Segment(net: index, start: .pin(identity), end: .point(label.position), path: path))
    }

    // MARK: - Wired nets

    private mutating func connectNets() {
        func span(_ index: Int) -> Int {
            let points = circuit.nets[index].pins.map { pinPoints[$0.part][$0.pin] }
            guard !points.isEmpty else { return 0 }
            return points.map(\.x).max()! - points.map(\.x).min()! + points.map(\.y).max()! - points.map(\.y).min()!
        }
        let wired = circuit.nets.indices
            .filter { !circuit.nets[$0].usesSymbols && circuit.nets[$0].pins.count > 1 }
            .sorted { (span($0), $0) < (span($1), $1) }
        var failed: [(net: Int, part: Int, pin: Int)] = []

        for index in wired {
            var waiting = circuit.nets[index].pins
            // Start with the closest pair.
            var first = (a: 0, b: 1, distance: Int.max)
            for a in waiting.indices {
                for b in waiting.indices where b > a {
                    let distance = pinPoints[waiting[a].part][waiting[a].pin]
                        .manhattanDistance(to: pinPoints[waiting[b].part][waiting[b].pin])
                    if distance < first.distance { first = (a, b, distance) }
                }
            }
            let root = waiting[first.a]
            var tree: [GridPoint] = [pinPoints[root.part][root.pin]]
            var mine: [Int] = []
            waiting.remove(at: first.a)
            var next = Optional(first.b - 1)
            while !waiting.isEmpty {
                let chosen = next ?? waiting.indices.min { a, b in
                    func distance(_ i: Int) -> Int {
                        let p = pinPoints[waiting[i].part][waiting[i].pin]
                        return tree.map { $0.manhattanDistance(to: p) }.min()!
                    }
                    return distance(a) < distance(b)
                }!
                next = nil
                let (part, pin) = waiting.remove(at: chosen)
                let start = pinPoints[part][pin]
                let targets = Set(tree.filter { router.canJoin($0, net: index) || $0 == pinPoints[root.part][root.pin] })
                let longest = min(70, max(30, start.manhattanDistance(to: tree[0]) * 2 + 8))
                guard let route = router.route(from: start, preferring: outward(part, pin), to: targets, net: index, longest: longest),
                      route.crossings <= 8, route.length <= longest else {
                    failed.append((index, part, pin))
                    continue
                }
                let end = route.path.last!
                let node = split(net: index, at: end, segments: &mine)
                    ?? .pin(circuit.pin(root.part, root.pin))
                router.occupy(route.path, net: index)
                mine.append(segments.count)
                segments.append(Segment(net: index, start: .pin(circuit.pin(part, pin)), end: node, path: route.path))
                tree += Self.cells(of: route.path)
            }
        }

        // Pins too awkward to reach are named at both ends instead.
        for (net, part, pin) in failed {
            if symbolNodes[net].isEmpty {
                let root = circuit.nets[net].pins.first { other in
                    !failed.contains { $0.net == net && $0.part == other.part && $0.pin == other.pin }
                } ?? circuit.nets[net].pins[0]
                if !(root.part == part && root.pin == pin) {
                    addSymbol(part: root.part, pin: root.pin, net: net, id: nil)
                }
            }
            addSymbol(part: part, pin: pin, net: net, id: nil)
        }
    }

    private static func cells(of path: [GridPoint]) -> [GridPoint] {
        var result = path.isEmpty ? [] : [path[0]]
        for (a, b) in zip(path, path.dropFirst()) {
            let step = GridPoint(x: (b.x - a.x).signum(), y: (b.y - a.y).signum())
            var p = a
            while p != b {
                p = p + step
                result.append(p)
            }
        }
        return result
    }

    /// The node at `point` of a tree, cutting the segment that passes through it in two.
    private mutating func split(net: Int, at point: GridPoint, segments mine: inout [Int]) -> Node? {
        for index in mine {
            let segment = segments[index]
            if point == segment.path.first { return segment.start }
            if point == segment.path.last { return segment.end }
        }
        for index in mine {
            let segment = segments[index]
            let path = segment.path
            for i in 0..<(path.count - 1) {
                let a = path[i], b = path[i + 1]
                let onX = a.y == b.y && point.y == a.y && point.x >= min(a.x, b.x) && point.x <= max(a.x, b.x)
                let onY = a.x == b.x && point.x == a.x && point.y >= min(a.y, b.y) && point.y <= max(a.y, b.y)
                guard onX || onY else { continue }
                let node = Node.point(point)
                var head = Array(path[0...i])
                if head.last != point { head.append(point) }
                var tail = Array(path[(i + 1)...])
                if tail.first != point { tail.insert(point, at: 0) }
                segments[index] = Segment(net: net, start: segment.start, end: node, path: head)
                mine.append(segments.count)
                segments.append(Segment(net: net, start: node, end: segment.end, path: tail))
                pointNets[point] = net
                return node
            }
        }
        return nil
    }

    // MARK: - View wires

    private func makeWires() -> (
        [Wire], [UUID: SchematicSheet.WireSides], [Int: [UUID]], [UUID: Int], [UUID: String]
    ) {
        var builder = NetlistBuilder(document: source, catalog: catalog)
        let netlist = builder.build()
        // The stored connections, for finding which stored wires stand behind a view wire.
        var graph: [NodeKey: [(to: NodeKey, wire: UUID?)]] = [:]
        for (a, b) in netlist.links {
            graph[a, default: []].append((b, nil))
            graph[b, default: []].append((a, nil))
        }
        for wire in netlist.wires {
            graph[wire.start, default: []].append((wire.end, wire.id))
            graph[wire.end, default: []].append((wire.start, wire.id))
        }
        var stored: [Int: [UUID]] = [:]
        var netOfRaw: [Int: Int] = [:]
        for (pin, net) in circuit.netOfID {
            if let raw = netlist.net(pin.componentID, pin.pinID) { netOfRaw[raw] = net }
        }
        for wire in netlist.wires {
            if let raw = netlist.netOfKey[wire.start], let net = netOfRaw[raw] {
                stored[net, default: []].append(wire.id)
            }
        }

        func path(from a: SchematicPin, to b: SchematicPin) -> [UUID] {
            let start = NodeKey.pin(a.componentID, a.pinID), goal = NodeKey.pin(b.componentID, b.pinID)
            var came: [NodeKey: (from: NodeKey, wire: UUID?)] = [start: (start, nil)]
            var queue = [start]
            var head = 0
            while head < queue.count, came[goal] == nil {
                let key = queue[head]
                head += 1
                for edge in graph[key] ?? [] where came[edge.to] == nil {
                    came[edge.to] = (key, edge.wire)
                    queue.append(edge.to)
                }
            }
            var ids: [UUID] = []
            var key = goal
            while key != start, let step = came[key] {
                if let wire = step.wire { ids.append(wire) }
                key = step.from
            }
            return ids.reversed()
        }

        var adjacent: [Int: [Node: [Int]]] = [:]
        for (index, segment) in segments.enumerated() {
            adjacent[segment.net, default: [:]][segment.start, default: []].append(index)
            adjacent[segment.net, default: [:]][segment.end, default: []].append(index)
        }
        /// Pins and symbols reachable from `node` without going along segment `skipped`.
        func side(_ node: Node, net: Int, skipping skipped: Int) -> (pins: [SchematicPin], symbol: Bool) {
            var seen: Set<Node> = [node]
            var queue = [node]
            var pins: [SchematicPin] = []
            var symbol = false
            while let next = queue.popLast() {
                if case .pin(let pin) = next { pins.append(pin) }
                if symbolNodes[net].contains(next) { symbol = true }
                for index in adjacent[net]?[next] ?? [] where index != skipped {
                    let other = segments[index].start == next ? segments[index].end : segments[index].start
                    if seen.insert(other).inserted { queue.append(other) }
                }
            }
            return (pins, symbol)
        }

        var result: [Wire] = []
        var sides: [UUID: SchematicSheet.WireSides] = [:]
        var used: Set<UUID> = []
        let storedByID = Dictionary(source.wires.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var keys: [UUID: String] = [:]
        var nets: [UUID: Int] = [:]

        for (index, segment) in segments.enumerated() {
            let start = side(segment.start, net: segment.net, skipping: index)
            let end = side(segment.end, net: segment.net, skipping: index)
            func representative(_ pins: [SchematicPin]) -> SchematicPin? {
                pins.min { $0.key < $1.key }
            }
            var candidates: [UUID] = []
            if let a = representative(start.pins), let b = representative(end.pins) ?? representative(circuit.nets[segment.net].pins.map { circuit.pin($0.part, $0.pin) }.filter { !start.pins.contains($0) }) {
                candidates = path(from: a, to: b)
            }
            let chosen = candidates.first { !used.contains($0) }
            let text = "\(Self.describe(segment.start))>\(Self.describe(segment.end))"
            let id = chosen ?? Self.identifier("wire", text)
            used.insert(id)

            func endpoint(_ node: Node) -> PinEndpoint {
                switch node {
                case .pin(let pin): return .componentPin(componentID: pin.componentID, pinID: pin.pinID)
                case .point(let point): return .gridJunction(point)
                }
            }
            let color = chosen.flatMap { storedByID[$0]?.color }
                ?? stored[segment.net]?.first.flatMap { storedByID[$0]?.color }
                ?? .green
            var wire = Wire(
                id: id, start: endpoint(segment.start), end: endpoint(segment.end), color: color,
                waypoints: Array(segment.path.dropFirst().dropLast()),
                label: chosen.flatMap { storedByID[$0]?.label } ?? ""
            )
            if let route = source.schematicRoutes[text] { wire.waypoints = route }
            keys[id] = text
            nets[id] = segment.net
            result.append(wire)
            sides[id] = SchematicSheet.WireSides(startPins: start.pins, endPins: end.pins, startHasSymbol: start.symbol && !end.symbol)
        }
        return (result, sides, stored, nets, keys)
    }

    // MARK: - Names and notes not tied to a pin

    private func looseNetLabels() -> [NetLabel] {
        let shown = Set(circuit.nets.filter { !$0.pins.isEmpty }.flatMap(\.labelIDs))
        var x = bounds.minX
        return source.netLabels.filter { !shown.contains($0.id) }.map { label in
            var copy = label
            copy.position = source.schematicPositions[label.id.uuidString] ?? GridPoint(x: x, y: bounds.maxY + 3)
            x += SchematicPlacer.flagWidth(label.name) + 2
            return copy
        }
    }

    private var bounds: SchematicRect {
        bodies.dropFirst().reduce(bodies.first ?? SchematicRect(minX: 0, minY: 0, maxX: 0, maxY: 0)) { $0.union($1) }
    }

    /// Notes keep their own places; new ones stack above the drawing.
    private func noteLabels() -> [CanvasLabel] {
        var y = bounds.minY - 4
        return source.labels.reversed().map { label in
            var copy = label
            if let position = source.schematicPositions[label.id.uuidString] {
                copy.position = position
            } else {
                copy.position = GridPoint(x: (bounds.minX + bounds.maxX) / 2, y: y)
                y -= max(2, Int(label.fontSize / 8))
            }
            return copy
        }.reversed()
    }

    // MARK: - Identifiers

    static func labelKey(_ pin: SchematicPin) -> String { "name.\(pin.key)" }

    private static func describe(_ node: Node) -> String {
        switch node {
        case .pin(let pin): return pin.key
        case .point(let point): return "\(point.x),\(point.y)"
        }
    }

    /// A repeatable ID, so a generated wire keeps it across rebuilds.
    static func identifier(_ kind: String, _ text: String) -> UUID {
        var first: UInt64 = 0xcbf29ce484222325, second: UInt64 = 0x84222325cbf29ce4
        for byte in "\(kind):\(text)".utf8 {
            first = (first ^ UInt64(byte)) &* 0x100000001b3
            second = (second &+ UInt64(byte)) &* 0x9E3779B97F4A7C15
        }
        var bytes = withUnsafeBytes(of: (first, second)) { Array($0) }
        bytes[6] = bytes[6] & 0x0F | 0x50
        bytes[8] = bytes[8] & 0x3F | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
