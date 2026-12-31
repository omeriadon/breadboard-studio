import CircuitCore
import Foundation

/// A two-layer grid router for the connections that have no copper yet.
///
/// Tracks run straight or at 45° on a 1.27 mm grid, change layer through vias on the 2.54 mm grid,
/// and are checked against every pad, hole, track, via and board edge as they are laid, so the
/// result passes the design rule check. Copper that is already on the board is never moved or
/// removed. A net that cannot get through may take another net's routed track up and try both
/// again. What still does not fit is left as an airwire.
public enum PCBAutoRouter {
    public struct Result: Equatable, Sendable {
        public var traces: [PCBTrace]
        public var vias: [PCBVia]
        /// The connections still open with the new copper in place.
        public var unrouted: [RatsnestAirwire]
        /// Connections that were open before and are made now.
        public var routedCount: Int
    }

    public static let trackWidthMM = 0.4
    private static let edgeClearanceMM = 0.25
    private static let step = PCBGeometry.millimetresPerGridUnit / 2

    /// Routes on a copy of `document`. Returns `nil` when cancelled.
    public static func route(
        document: CircuitDocument,
        catalog: ComponentCatalog = .shared,
        rules: PCBRules = PCBRules(),
        isCancelled: @Sendable () -> Bool = { Task.isCancelled }
    ) -> Result? {
        let airwires = PCBSyncEngine.ratsnestReport(document: document, catalog: catalog).airwires
        guard !airwires.isEmpty else { return Result(traces: [], vias: [], unrouted: [], routedCount: 0) }

        var traces: [PCBTrace] = []
        var vias: [PCBVia] = []
        for board in document.pcbBoards {
            let wanted = airwires.filter { $0.boardID == board.id }
            guard !wanted.isEmpty else { continue }
            var session = Session(document: document, board: board, catalog: catalog, rules: rules)
            guard let routes = session.run(wanted.sorted { ($0.lengthMM, $0.netName) < ($1.lengthMM, $1.netName) }, isCancelled: isCancelled) else {
                return nil
            }
            for route in routes {
                traces += route.traces
                vias += route.vias
            }
        }

        var routed = document
        routed.pcbTraces += traces
        routed.pcbVias += vias
        let left = PCBSyncEngine.ratsnestReport(document: routed, catalog: catalog).airwires
        return Result(traces: traces, vias: vias, unrouted: left, routedCount: max(0, airwires.count - left.count))
    }

    // MARK: - Copper on the board

    private struct Obstacle {
        var shape: PCBShape
        var front: Bool
        var back: Bool
        /// Copper of the same net may be crossed. Empty never matches.
        var net: String
        /// The connection that laid it, or `nil` for copper that may not be taken up.
        var owner: Int?
    }

    private struct Connection {
        var net: String
        var from: RatsnestPad
        var to: RatsnestPad
    }

    private struct Route {
        var traces: [PCBTrace] = []
        var vias: [PCBVia] = []
        var obstacles: [Int] = []
    }

    private struct Session {
        let origin: PCBPointMM
        let columns: Int
        let rows: Int
        let pads: [PCBCopperPad]
        let padNets: [String]
        let fixedTraces: [PCBTrace]
        let fixedVias: [PCBVia]

        let rules: PCBRules
        let trackWidthMM: Double
        let clearanceMM: Double
        let viaDiameterMM: Double

        var obstacles: [Obstacle] = []
        var alive: [Bool] = []
        /// Obstacle indices by 2.54 mm cell.
        var cells: [SIMD2<Int32>: [Int]] = [:]

        init(document: CircuitDocument, board: PCBBoardInstance, catalog: ComponentCatalog, rules: PCBRules) {
            self.rules = rules
            trackWidthMM = rules.trackWidthMM
            // A little over the design rule minimum, so rounding never trips it.
            clearanceMM = rules.clearanceMM + 0.01
            viaDiameterMM = rules.viaDiameterMM
            origin = PCBPointMM(board.position)
            columns = board.size.width * 2 + 1
            rows = board.size.height * 2 + 1
            let model = PCBCopperModel(document: document, catalog: catalog)
            let nets = PCBSyncEngine.logicalNets(document: document, catalog: catalog)
            pads = model.pads
            padNets = model.pads.enumerated().map { index, pad in
                let name = nets.name(pad.componentID, pad.pinID)
                // An unconnected pad is a net of its own.
                return name.isEmpty ? "\u{1}\(index)" : name
            }
            fixedTraces = document.pcbTraces.filter { !$0.points.isEmpty }
            fixedVias = document.pcbVias

            for (index, pad) in model.pads.enumerated() {
                add(Obstacle(
                    shape: pad.copper, front: pad.layers.contains(.frontCopper),
                    back: pad.layers.contains(.backCopper), net: padNets[index], owner: nil
                ))
            }
            for hole in model.holes {
                add(Obstacle(shape: hole.shape, front: true, back: true, net: "", owner: nil))
            }
            for trace in fixedTraces {
                let points = trace.pointsMM
                for (a, b) in zip(points, points.dropFirst()) {
                    add(Obstacle(
                        shape: .capsule(a, b, radius: trace.widthMM / 2), front: trace.layer == .frontCopper,
                        back: trace.layer == .backCopper, net: trace.netName, owner: nil
                    ))
                }
            }
            for via in fixedVias {
                let point = PCBPointMM(via.position)
                // A via carries the net of whatever it joins.
                let net = fixedTraces.first { trace in
                    let points = trace.pointsMM
                    return zip(points, points.dropFirst()).contains { PCBShape.distance(point, toSegment: $0, $1) < 0.01 }
                }?.netName ?? ""
                add(Obstacle(shape: .circle(point, diameter: via.outerDiameterMM), front: true, back: true, net: net, owner: nil))
            }
        }

        mutating func add(_ obstacle: Obstacle) {
            let index = obstacles.count
            obstacles.append(obstacle)
            alive.append(true)
            for key in Self.keys(obstacle.shape, grow: 0) {
                cells[key, default: []].append(index)
            }
        }

        static func keys(_ shape: PCBShape, grow: Double) -> [SIMD2<Int32>] {
            let box: (Double, Double, Double, Double)
            switch shape {
            case let .capsule(a, b, r):
                box = (min(a.x, b.x) - r, min(a.y, b.y) - r, max(a.x, b.x) + r, max(a.y, b.y) + r)
            case let .box(c, w, h):
                box = (c.x - w, c.y - h, c.x + w, c.y + h)
            }
            let size = 2.54
            var result: [SIMD2<Int32>] = []
            for x in Int32(((box.0 - grow) / size).rounded(.down))...Int32(((box.2 + grow) / size).rounded(.down)) {
                for y in Int32(((box.1 - grow) / size).rounded(.down))...Int32(((box.3 + grow) / size).rounded(.down)) {
                    result.append(SIMD2(x, y))
                }
            }
            return result
        }

        // MARK: Legality

        /// The routed connections in the way of `shape`, or `nil` when it can never go there.
        func blockers(_ shape: PCBShape, front: Bool, net: String) -> Set<Int>? {
            var result: Set<Int> = []
            for key in Self.keys(shape, grow: clearanceMM) {
                for index in cells[key] ?? [] where alive[index] {
                    let other = obstacles[index]
                    guard front ? other.front : other.back, other.net != net || other.net.isEmpty,
                          shape.gap(to: other.shape) < clearanceMM else { continue }
                    guard let owner = other.owner else { return nil }
                    result.insert(owner)
                }
            }
            return result
        }

        func isInside(_ point: PCBPointMM, radius: Double) -> Bool {
            let margin = radius + edgeClearanceMM
            return point.x - origin.x >= margin && point.y - origin.y >= margin
                && origin.x + Double(columns - 1) * step - point.x >= margin
                && origin.y + Double(rows - 1) * step - point.y >= margin
        }

        func blockers(from a: PCBPointMM, to b: PCBPointMM, front: Bool, net: String) -> Set<Int>? {
            guard isInside(a, radius: trackWidthMM / 2), isInside(b, radius: trackWidthMM / 2) else { return nil }
            return blockers(.capsule(a, b, radius: trackWidthMM / 2), front: front, net: net)
        }

        /// A via keeps off every pad, its own net's included, so solder cannot wick away.
        func viaBlockers(at point: PCBPointMM, net: String) -> Set<Int>? {
            guard isInside(point, radius: viaDiameterMM / 2) else { return nil }
            let shape = PCBShape.circle(point, diameter: viaDiameterMM)
            if pads.contains(where: { shape.gap(to: $0.copper) < clearanceMM }) { return nil }
            guard let front = blockers(shape, front: true, net: net),
                  let back = blockers(shape, front: false, net: net) else { return nil }
            return front.union(back)
        }

        // MARK: Nodes

        /// Grid position, layer and all, packed into one integer.
        func node(_ column: Int, _ row: Int, _ layer: Int) -> Int {
            (row * columns + column) * 2 + layer
        }

        func point(_ node: Int) -> PCBPointMM {
            let cell = node / 2
            return PCBPointMM(x: origin.x + Double(cell % columns) * step, y: origin.y + Double(cell / columns) * step)
        }

        func nodes(near point: PCBPointMM, radius: Double) -> [(column: Int, row: Int)] {
            let firstColumn = max(0, Int(((point.x - radius - origin.x) / step).rounded(.up)))
            let lastColumn = min(columns - 1, Int(((point.x + radius - origin.x) / step).rounded(.down)))
            let firstRow = max(0, Int(((point.y - radius - origin.y) / step).rounded(.up)))
            let lastRow = min(rows - 1, Int(((point.y + radius - origin.y) / step).rounded(.down)))
            guard firstColumn <= lastColumn, firstRow <= lastRow else { return [] }
            return (firstRow...lastRow).flatMap { row in (firstColumn...lastColumn).map { (column: $0, row: row) } }
        }

        /// Where a track of `net` may start or end on the copper already joined to `pad`, with
        /// the short lead from that copper to the grid node.
        func terminals(of pad: RatsnestPad, net: String, routes: [Route]) -> [Int: [PCBPointMM]] {
            var shapes: [(shape: PCBShape, front: Bool, back: Bool, pad: Int?)] = []
            for (index, candidate) in pads.enumerated() where padNets[index] == net {
                shapes.append((
                    candidate.copper, candidate.layers.contains(.frontCopper),
                    candidate.layers.contains(.backCopper), index
                ))
            }
            let traces = fixedTraces.filter { $0.netName == net } + routes.flatMap(\.traces).filter { $0.netName == net }
            for trace in traces {
                let points = trace.pointsMM
                for (a, b) in zip(points, points.dropFirst()) {
                    shapes.append((
                        .capsule(a, b, radius: trace.widthMM / 2), trace.layer == .frontCopper,
                        trace.layer == .backCopper, nil
                    ))
                }
            }
            for via in fixedVias + routes.flatMap(\.vias) {
                shapes.append((.circle(PCBPointMM(via.position), diameter: via.outerDiameterMM), true, true, nil))
            }

            // Spread out from the pad through everything it touches.
            guard let start = shapes.indices.first(where: { index in
                shapes[index].pad.map { pads[$0].componentID == pad.componentID && pads[$0].number == pad.padNumber } ?? false
            }) else { return [:] }
            var reached: Set<Int> = [start]
            var waiting = [start]
            while let next = waiting.popLast() {
                for other in shapes.indices where !reached.contains(other) {
                    let touches = (shapes[next].front && shapes[other].front || shapes[next].back && shapes[other].back)
                        && shapes[next].shape.gap(to: shapes[other].shape) < 1e-6
                    // Pads of one terminal are joined inside the part.
                    let internally = shapes[next].pad.flatMap { a in
                        shapes[other].pad.map { b in
                            pads[a].componentID == pads[b].componentID && pads[a].pinID == pads[b].pinID
                        }
                    } ?? false
                    if touches || internally {
                        reached.insert(other)
                        waiting.append(other)
                    }
                }
            }

            var result: [Int: [PCBPointMM]] = [:]
            func offer(_ node: Int, _ lead: [PCBPointMM]) {
                if let old = result[node], Self.length(old) <= Self.length(lead) { return }
                result[node] = lead
            }
            for index in reached.sorted() {
                let item = shapes[index]
                let layers = (item.front ? [0] : []) + (item.back ? [1] : [])
                if let padIndex = item.pad {
                    let centre = pads[padIndex].center
                    for spot in nodes(near: centre, radius: 2 * step) {
                        for layer in layers {
                            let node = node(spot.column, spot.row, layer)
                            let target = point(node)
                            let lead = [centre] + (centre.distance(to: target) < 1e-6 ? [] : PCBEditing.elbow(from: centre, to: target))
                            let clear = zip(lead, lead.dropFirst()).allSatisfy {
                                blockers(from: $0, to: $1, front: layer == 0, net: net)?.isEmpty == true
                            }
                            if clear { offer(node, lead) }
                        }
                    }
                } else if case let .capsule(a, b, _) = item.shape {
                    // Anywhere along a track, or on a via.
                    let reach = a.distance(to: b) / 2 + 0.01
                    let middle = PCBPointMM(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    for spot in nodes(near: middle, radius: reach) {
                        for layer in layers {
                            let node = node(spot.column, spot.row, layer)
                            if PCBShape.distance(point(node), toSegment: a, b) < 0.005 {
                                offer(node, [point(node)])
                            }
                        }
                    }
                }
            }
            return result
        }

        static func length(_ path: [PCBPointMM]) -> Double {
            zip(path, path.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        }

        // MARK: Search

        private static let directions = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]

        /// The cheapest path between two sets of nodes. With `ripping`, routed tracks may be
        /// crossed at a price, which rises for those that have been taken up before.
        mutating func search(
            net: String, sources: [Int: [PCBPointMM]], targets: [Int: [PCBPointMM]],
            ripping: Bool, history: [Int]
        ) -> (nodes: [Int], blockers: Set<Int>)? {
            guard !sources.isEmpty, !targets.isEmpty else { return nil }
            // Nine headings per node: eight directions and "none yet".
            let count = columns * rows * 2 * 9
            var cost = [Double](repeating: .infinity, count: count)
            var parent = [Int](repeating: -1, count: count)
            var queue = Heap()

            var minColumn = columns, maxColumn = 0, minRow = rows, maxRow = 0
            for node in targets.keys {
                let cell = node / 2
                minColumn = min(minColumn, cell % columns)
                maxColumn = max(maxColumn, cell % columns)
                minRow = min(minRow, cell / columns)
                maxRow = max(maxRow, cell / columns)
            }
            func estimate(_ column: Int, _ row: Int) -> Double {
                let dx = Double(max(minColumn - column, column - maxColumn, 0))
                let dy = Double(max(minRow - row, row - maxRow, 0))
                return max(dx, dy) + 0.414 * min(dx, dy)
            }

            for (node, lead) in sources.sorted(by: { $0.key < $1.key }) {
                let state = node * 9 + 8
                cost[state] = Self.length(lead) / step
                queue.push(state, cost[state] + estimate(node / 2 % columns, node / 2 / columns))
            }

            var known: [Int: Set<Int>?] = [:]
            func penalty(_ blocked: Set<Int>?) -> Double? {
                guard let blocked else { return nil }
                if blocked.isEmpty { return 0 }
                return ripping ? blocked.reduce(0) { $0 + 25 * Double(1 + history[$1]) } : nil
            }

            var visited = [Bool](repeating: false, count: count)
            while let state = queue.pop() {
                if visited[state] { continue }
                visited[state] = true
                let node = state / 9
                let heading = state % 9
                if targets[node] != nil {
                    var path = [node]
                    var blocked: Set<Int> = []
                    var current = state
                    while parent[current] >= 0 {
                        let previous = parent[current] / 9
                        let now = current / 9
                        if previous != now {
                            path.append(previous)
                            if previous / 2 == now / 2 {
                                blocked.formUnion(viaBlockers(at: point(now), net: net) ?? [])
                            } else {
                                blocked.formUnion(blockers(from: point(previous), to: point(now), front: now % 2 == 0, net: net) ?? [])
                            }
                        }
                        current = parent[current]
                    }
                    return (path.reversed(), blocked)
                }

                let cell = node / 2
                let layer = node % 2
                let column = cell % columns
                let row = cell / columns
                func relax(_ next: Int, _ price: Double, _ column: Int, _ row: Int) {
                    let total = cost[state] + price
                    if total < cost[next] {
                        cost[next] = total
                        parent[next] = state
                        queue.push(next, total + estimate(column, row))
                    }
                }

                for (direction, move) in Self.directions.enumerated() {
                    var turn = 0
                    if heading < 8 {
                        turn = min((direction - heading + 8) % 8, (heading - direction + 8) % 8)
                        // No sharper than a right angle.
                        if turn > 2 { continue }
                    }
                    let nextColumn = column + move.0
                    let nextRow = row + move.1
                    guard nextColumn >= 0, nextColumn < columns, nextRow >= 0, nextRow < rows else { continue }
                    let next = self.node(nextColumn, nextRow, layer)
                    // One cache entry per edge, keyed by its lower end.
                    let key = direction < 4 ? node * 8 + direction : next * 8 + direction - 4
                    let blocked: Set<Int>?
                    if let cached = known[key] {
                        blocked = cached
                    } else {
                        blocked = blockers(from: point(node), to: point(next), front: layer == 0, net: net)
                        known[key] = .some(blocked)
                    }
                    guard let extra = penalty(blocked) else { continue }
                    let length = direction % 2 == 0 ? 1.0 : 1.414
                    // The front favours running across and the back up and down.
                    let against = direction % 2 != 0 ? 0.05 : (direction % 4 == 0) == (layer == 0) ? 0 : 0.2
                    relax(next * 9 + direction, length + against + (turn == 0 ? 0 : turn == 1 ? 0.3 : 1.2) + extra, nextColumn, nextRow)
                }
                // Through to the other side, on the full grid only.
                if column % 2 == 0, row % 2 == 0, let extra = penalty(viaBlockers(at: point(node), net: net)) {
                    relax((node ^ 1) * 9 + 8, 9 + extra, column, row)
                }
            }
            return nil
        }

        // MARK: Laying copper

        func copper(path: [Int], lead: [PCBPointMM], tail: [PCBPointMM], net: String) -> Route {
            var route = Route()
            var run = lead
            var layer = path[0] % 2
            func finish() {
                // Drop repeats and the middle of straight lines.
                var line: [PCBPointMM] = []
                for point in run {
                    if let last = line.last, last.distance(to: point) < 1e-6 { continue }
                    if line.count >= 2 {
                        let a = line[line.count - 2]
                        let b = line[line.count - 1]
                        let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
                        let ahead = (b.x - a.x) * (point.x - b.x) + (b.y - a.y) * (point.y - b.y)
                        if abs(cross) < 1e-6, ahead > 0 { line.removeLast() }
                    }
                    line.append(point)
                }
                if line.count > 1 {
                    route.traces.append(PCBTrace(
                        layer: layer == 0 ? .frontCopper : .backCopper, widthMM: trackWidthMM, path: line, netName: net
                    ))
                }
            }
            for node in path {
                if node % 2 != layer {
                    let spot = point(node)
                    finish()
                    let pitch = PCBGeometry.millimetresPerGridUnit
                    route.vias.append(PCBVia(position: GridPoint(
                        x: Int((spot.x / pitch).rounded()), y: Int((spot.y / pitch).rounded())
                    ), drillMM: rules.viaDrillMM, outerDiameterMM: viaDiameterMM))
                    run = [spot]
                    layer = node % 2
                } else {
                    run.append(point(node))
                }
            }
            run += tail.reversed()
            finish()
            return route
        }

        // MARK: Ordering

        /// Routes each connection, taking up and retrying whole nets that are in the way.
        /// Returns `nil` when cancelled.
        mutating func run(_ airwires: [RatsnestAirwire], isCancelled: @Sendable () -> Bool) -> [Route]? {
            let connections = airwires.map { Connection(net: $0.netName, from: $0.from, to: $0.to) }
            var routes = [Route](repeating: Route(), count: connections.count)
            var done = [Bool](repeating: false, count: connections.count)
            var history = [Int](repeating: 0, count: connections.count)
            var queue = Array(connections.indices)
            var rips = connections.count * 6
            var best: (count: Int, routes: [Route]) = (0, routes)
            var head = 0

            while head < queue.count {
                if isCancelled() { return nil }
                let index = queue[head]
                head += 1
                if done[index] { continue }
                let connection = connections[index]
                let sources = terminals(of: connection.from, net: connection.net, routes: routes)
                let targets = terminals(of: connection.to, net: connection.net, routes: routes)
                // Another track of the net may have joined them already.
                if let shared = sources.keys.first(where: { targets[$0] != nil }),
                   sources[shared]!.count == 1, targets[shared]!.count == 1 {
                    done[index] = true
                    continue
                }
                var found = search(net: connection.net, sources: sources, targets: targets, ripping: false, history: history)
                if found == nil, rips > 0 {
                    found = search(net: connection.net, sources: sources, targets: targets, ripping: true, history: history)
                }
                guard let found, let lead = sources[found.nodes.first!], let tail = targets[found.nodes.last!] else {
                    continue
                }

                // Take up every net that is in the way, whole, since its tracks lean on each other.
                let inTheWay = Set(found.blockers.map { connections[$0].net })
                for other in connections.indices where inTheWay.contains(connections[other].net) && done[other] {
                    for obstacle in routes[other].obstacles { alive[obstacle] = false }
                    routes[other] = Route()
                    done[other] = false
                    history[other] += 1
                    queue.append(other)
                    rips -= 1
                }

                var route = copper(path: found.nodes, lead: lead, tail: tail, net: connection.net)
                for trace in route.traces {
                    let points = trace.pointsMM
                    for (a, b) in zip(points, points.dropFirst()) {
                        route.obstacles.append(obstacles.count)
                        add(Obstacle(
                            shape: .capsule(a, b, radius: trace.widthMM / 2), front: trace.layer == .frontCopper,
                            back: trace.layer == .backCopper, net: connection.net, owner: index
                        ))
                    }
                }
                for via in route.vias {
                    route.obstacles.append(obstacles.count)
                    add(Obstacle(
                        shape: .circle(PCBPointMM(via.position), diameter: via.outerDiameterMM),
                        front: true, back: true, net: connection.net, owner: index
                    ))
                }
                routes[index] = route
                done[index] = true

                let count = done.count { $0 }
                if count > best.count { best = (count, routes) }
                if count == connections.count { break }
            }
            return done.count { $0 } >= best.count ? routes : best.routes
        }
    }

    /// A binary min-heap of search states.
    private struct Heap {
        private var items: [(state: Int, priority: Double)] = []

        mutating func push(_ state: Int, _ priority: Double) {
            items.append((state, priority))
            var child = items.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                if items[parent].priority <= items[child].priority { break }
                items.swapAt(parent, child)
                child = parent
            }
        }

        mutating func pop() -> Int? {
            guard let first = items.first else { return nil }
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var parent = 0
                while true {
                    var child = parent * 2 + 1
                    if child >= items.count { break }
                    if child + 1 < items.count, items[child + 1].priority < items[child].priority { child += 1 }
                    if items[parent].priority <= items[child].priority { break }
                    items.swapAt(parent, child)
                    parent = child
                }
            }
            return first.state
        }
    }
}
