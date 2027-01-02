import CircuitCore
import Foundation

/// Takes a circuit drawn any way at all and builds it on a breadboard: parts in the holes, sources
/// and instruments beside the board, power on the rails and one jumper for every other join.
///
/// Only positions, boards, wires and net names change. The result is an ordinary document, so every
/// part and jumper can be moved afterwards. The electrical connections are checked against the
/// original before anything is returned.
public enum BreadboardAutoLayout {
    public enum Failure: LocalizedError, Equatable, Sendable {
        case noParts
        case connectionsChanged

        public var errorDescription: String? {
            switch self {
            case .noParts:
                "Add some parts first"
            case .connectionsChanged:
                "This circuit could not be laid out without changing how it is connected, so it was left as it was"
            }
        }
    }

    public struct Result: Sendable {
        public let document: CircuitDocument
        /// Labels of parts that do not fit breadboard holes and sit below the board, wired in.
        public let partsBesideBoard: [String]
    }

    public static func layOut(
        _ document: CircuitDocument,
        catalog: ComponentCatalog = .shared
    ) throws -> Result {
        guard !document.components.isEmpty else { throw Failure.noParts }
        var planner = Planner(document: document, catalog: catalog)
        let result = planner.plan()
        guard connections(of: result.document, catalog: catalog) == connections(of: document, catalog: catalog) else {
            throw Failure.connectionsChanged
        }
        return result
    }

    /// The pins of every net, independent of how the nets happen to be numbered.
    static func connections(of document: CircuitDocument, catalog: ComponentCatalog = .shared) -> Set<Set<String>> {
        var builder = NetlistBuilder(document: document, catalog: catalog)
        let netlist = builder.build()
        var nets: [Int: Set<String>] = [:]
        for component in document.components {
            for pin in document.descriptor(for: component.typeID, catalog: catalog)?.pins ?? [] {
                guard let net = netlist.net(component.id, pin.id) else { continue }
                nets[net, default: []].insert("\(component.id.uuidString).\(pin.id)")
            }
        }
        if let ground = netlist.groundNet {
            nets[ground, default: []].insert("ground")
        }
        return Set(nets.values)
    }
}

// MARK: - Planner

private struct Box {
    var minX: Int
    var minY: Int
    var maxX: Int
    var maxY: Int

    func overlaps(_ other: Box) -> Bool {
        minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
    }

    func covers(_ point: GridPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
}

private struct Part {
    var component: ComponentInstance
    let descriptor: ComponentDescriptor
    /// Net of each pin.
    let nets: [String: Int]
}

private enum Rail: String {
    case topNegative = "rail_top_neg"
    case topPositive = "rail_top_pos"
    case bottomPositive = "rail_bot_pos"
    case bottomNegative = "rail_bot_neg"
}

private struct PendingWire {
    var start: PinEndpoint
    var end: PinEndpoint
    var net: Int
    var color: WireColor
    var routingStyle: WireRoutingStyle
}

private struct Planner {
    private let document: CircuitDocument
    private let catalog: ComponentCatalog
    private let netlist: Netlist

    private var board = BreadboardInstance(kind: .half400, label: "BB1", position: .zero)
    /// Holes holding a leg, a jumper or a name, by position.
    private var taken: Set<GridPoint> = []
    /// Net of every strip a leg sits in.
    private var stripNets: [String: Int] = [:]
    private var bodies: [Box] = []
    private var wires: [Wire] = []
    private var pendingWires: [PendingWire] = []
    private var spareWires: [Int: [Wire]] = [:]
    private var signalColors: [Int: WireColor] = [:]

    init(document: CircuitDocument, catalog: ComponentCatalog) {
        self.document = document
        self.catalog = catalog
        var builder = NetlistBuilder(document: document, catalog: catalog)
        netlist = builder.build()
        for wire in netlist.wires {
            guard let net = netlist.netOfKey[wire.start],
                  let original = document.wires.first(where: { $0.id == wire.id }) else { continue }
            spareWires[net, default: []].append(original)
        }
    }

    // MARK: Plan

    mutating func plan() -> BreadboardAutoLayout.Result {
        var onBoard: [Part] = []
        var sources: [Part] = []
        var instruments: [Part] = []
        var unfit: [Part] = []
        var unknown: [ComponentInstance] = []

        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else {
                unknown.append(component)
                continue
            }
            var nets: [String: Int] = [:]
            for pin in descriptor.pins {
                nets[pin.id] = netlist.net(component.id, pin.id)
            }
            var upright = component
            upright.flippedHorizontal = false
            upright.flippedVertical = false
            let part = Part(component: upright, descriptor: descriptor, nets: nets)
            switch descriptor.category {
            case .power, .boards:
                sources.append(part)
            default:
                if ["voltmeter", "ammeter", "oscilloscope_probe", "dc_motor"].contains(descriptor.simulationModelID) {
                    instruments.append(part)
                } else {
                    onBoard.append(part)
                }
            }
        }

        let origin = layoutOrigin()
        let sourceWidth = sources.map { bounds(of: $0.component, $0.descriptor).width }.max() ?? 0
        let boardPosition = GridPoint(x: origin.x + (sources.isEmpty ? 0 : sourceWidth + 4), y: origin.y)
        let boards = candidateBoards(at: boardPosition)

        // Parts no breadboard can hold are found first against the widest candidate board,
        // so they do not force a bigger board while still letting wide DIPs fit on full830/custom.
        if let widest = boards.last {
            reset(board: widest)
            unfit = onBoard.filter { !fitsOnBoard($0) }
        }
        let unfitIDs = Set(unfit.map(\.component.id))
        onBoard = ordered(onBoard.filter { !unfitIDs.contains($0.component.id) }, sources: sources)

        var placed: [Part] = []
        // Parts side by side read best, so a longer board is preferred to stacking them.
        for (candidate, spaced) in [(boards[0], true), (boards[1], true), (boards[1], false), (boards[2], false)] {
            reset(board: candidate)
            placed = []
            for part in onBoard {
                guard let spot = placement(for: part, spaced: spaced) else { break }
                placed.append(commit(spot, for: part))
            }
            if placed.count == onBoard.count { break }
        }
        let placedIDs = Set(placed.map(\.component.id))
        unfit += onBoard.filter { !placedIDs.contains($0.component.id) }

        // Sources stack to the left, instruments to the right, everything else in a row below.
        var y = origin.y
        for index in sources.indices {
            sources[index].component = move(sources[index], toTopLeft: GridPoint(x: origin.x, y: y))
            y += bounds(of: sources[index].component, sources[index].descriptor).height + 3
        }
        y = origin.y
        let right = board.position.x + board.spec.gridSize.width + 3
        for index in instruments.indices {
            instruments[index].component = move(instruments[index], toTopLeft: GridPoint(x: right, y: y))
            y += bounds(of: instruments[index].component, instruments[index].descriptor).height + 3
        }
        var x = board.position.x
        let below = board.position.y + board.spec.gridSize.height + 3
        for index in unfit.indices {
            unfit[index].component = move(unfit[index], toTopLeft: GridPoint(x: x, y: below))
            x += bounds(of: unfit[index].component, unfit[index].descriptor).width + 3
        }

        wire(placed: placed, loose: sources + instruments + unfit)

        var moved: [UUID: ComponentInstance] = [:]
        for part in placed + sources + instruments + unfit {
            moved[part.component.id] = part.component
        }
        var result = document
        result.components = document.components.map { moved[$0.id] ?? $0 }
        result.breadboards = [board]
        result.netLabels = labels(for: placed + sources + instruments + unfit)
        result.wires = wires
        let wireIDs = Set(wires.map(\.id))
        result.wireBuses = document.wireBuses.filter { $0.wireIDs.allSatisfy(wireIDs.contains) }
        return BreadboardAutoLayout.Result(
            document: result,
            partsBesideBoard: unfit.map(\.component.label) + unknown.map(\.label)
        )
    }

    private mutating func reset(board: BreadboardInstance) {
        self.board = board
        taken = []
        stripNets = [:]
        bodies = []
    }

    private func candidateBoards(at position: GridPoint) -> [BreadboardInstance] {
        let existing = document.breadboards.first
        let id = existing?.id ?? UUID()
        let label = existing?.label ?? "BB1"
        let theme = existing?.colorTheme ?? "Classic Ivory"
        return [
            BreadboardInstance(id: id, kind: .half400, label: label, position: position, colorTheme: theme),
            BreadboardInstance(id: id, kind: .full830, label: label, position: position, colorTheme: theme),
            BreadboardInstance(id: id, kind: .custom, label: label, position: position, colorTheme: theme, customColumns: 100)
        ]
    }

    /// The top left of what is drawn now, moved clear of any circuit board layout.
    private func layoutOrigin() -> GridPoint {
        let points = document.components.map(\.position) + document.breadboards.map(\.position)
        var origin = GridPoint(x: points.map(\.x).min() ?? 2, y: points.map(\.y).min() ?? 2)
        if let top = document.pcbBoards.map(\.position.y).min() {
            origin.y = min(origin.y, top - 30)
        }
        return origin
    }

    /// Parts fed by the supply first, then whatever hangs off those, so neighbours are joined.
    private func ordered(_ parts: [Part], sources: [Part]) -> [Part] {
        let powerNets = Set(sources.flatMap(\.nets.values))
        var frontier = powerNets
        var waiting = parts
        var result: [Part] = []
        while !waiting.isEmpty {
            let index = waiting.firstIndex { !frontier.isDisjoint(with: $0.nets.values) } ?? 0
            let part = waiting.remove(at: index)
            result.append(part)
            // Following only signal nets keeps a series chain in order.
            let signals = Set(part.nets.values).subtracting(powerNets)
            if !signals.isEmpty {
                if let next = waiting.firstIndex(where: { !signals.isDisjoint(with: $0.nets.values) }) {
                    waiting.insert(waiting.remove(at: next), at: 0)
                    frontier = signals
                    continue
                }
            }
            frontier.formUnion(part.nets.values)
        }
        return result
    }

    // MARK: Placement

    private func bounds(of component: ComponentInstance, _ descriptor: ComponentDescriptor) -> (box: Box, width: Int, height: Int) {
        let size = descriptor.bodySize
        var points = [
            GridPoint(x: 0, y: 0),
            GridPoint(x: size.width, y: 0),
            GridPoint(x: 0, y: size.height),
            GridPoint(x: size.width, y: size.height)
        ]
        points += descriptor.pins.map(\.offset)
        let world = points.map { component.position + $0.rotated(by: component.rotation) }
        let box = Box(
            minX: world.map(\.x).min() ?? 0,
            minY: world.map(\.y).min() ?? 0,
            maxX: world.map(\.x).max() ?? 0,
            maxY: world.map(\.y).max() ?? 0
        )
        return (box, box.maxX - box.minX, box.maxY - box.minY)
    }

    private func move(_ part: Part, toTopLeft target: GridPoint) -> ComponentInstance {
        var component = part.component
        component.rotation = .deg0
        component.position = .zero
        let box = bounds(of: component, part.descriptor).box
        component.position = GridPoint(x: target.x - box.minX, y: target.y - box.minY)
        return component
    }

    /// Whether `part` can sit anywhere on the current empty board.
    private func fitsOnBoard(_ part: Part) -> Bool {
        let holes = board.spec.holes.filter { $0.kind == .terminalStrip }
        guard let first = part.descriptor.pins.first else { return false }
        let middle = board.position.y + 6
        for (turn, rotation) in Rotation.allCases.enumerated() {
            var component = part.component
            component.rotation = rotation
            for hole in holes {
                component.position = board.worldPosition(for: hole) - first.offset.rotated(by: rotation)
                if score(component, part, turn: turn, middle: middle, spaced: false) != nil {
                    return true
                }
            }
        }
        return false
    }

    /// The leftmost spot where every leg has a hole of its own net and the body covers no other part.
    /// `spaced` also keeps a free column between parts, so they read from left to right.
    private func placement(for part: Part, spaced: Bool) -> ComponentInstance? {
        let spec = board.spec
        let holes = spec.holes.filter { $0.kind == .terminalStrip }
        guard let first = part.descriptor.pins.first else { return nil }
        // Two-lead parts line up along row C.
        let middle = board.position.y + 6

        var best: (score: (Int, Int, Int), component: ComponentInstance)?
        for (turn, rotation) in Rotation.allCases.enumerated() {
            var component = part.component
            component.rotation = rotation
            for hole in holes {
                component.position = board.worldPosition(for: hole) - first.offset.rotated(by: rotation)
                guard let score = score(component, part, turn: turn, middle: middle, spaced: spaced) else { continue }
                if best == nil || score < best!.score {
                    best = (score, component)
                }
            }
        }
        return best?.component
    }

    private func score(
        _ component: ComponentInstance,
        _ part: Part,
        turn: Int,
        middle: Int,
        spaced: Bool
    ) -> (Int, Int, Int)? {
        var strips: [String: Int] = [:]
        var pinPoints: Set<GridPoint> = []
        var rightmost = Int.min
        for pin in part.descriptor.pins {
            let point = component.position + pin.offset.rotated(by: component.rotation)
            guard let hole = board.hole(atWorldPoint: point), hole.kind == .terminalStrip,
                  pinPoints.insert(point).inserted,
                  // The first two columns are kept for the power leads.
                  hole.localOffset.x > 2,
                  stripNets[hole.stripID] == nil,
                  let net = part.nets[pin.id],
                  strips[hole.stripID, default: net] == net else { return nil }
            strips[hole.stripID] = net
            rightmost = max(rightmost, point.x)
        }
        let box = bounds(of: component, part.descriptor).box
        // Bodies stay off the power rails.
        guard box.minY >= board.position.y + 3,
              box.maxY <= board.position.y + board.spec.gridSize.height - 4,
              !bodies.contains(where: { other in
                  spaced
                      ? box.minX <= other.maxX && other.minX <= box.maxX
                      : box.overlaps(other)
              }) else { return nil }
        return (max(rightmost, box.maxX), turn, abs((box.minY + box.maxY) / 2 - middle))
    }

    private mutating func commit(_ component: ComponentInstance, for part: Part) -> Part {
        for pin in part.descriptor.pins {
            let point = component.position + pin.offset.rotated(by: component.rotation)
            if let hole = board.hole(atWorldPoint: point), let net = part.nets[pin.id] {
                stripNets[hole.stripID] = net
                taken.insert(point)
            }
        }
        bodies.append(bounds(of: component, part.descriptor).box)
        var placed = part
        placed.component = component
        return placed
    }

    // MARK: Wiring

    /// The free hole of a strip or rail nearest to `point`, preferring one no body covers.
    private mutating func takeHole(strip: String, near point: GridPoint) -> PinEndpoint? {
        let free = board.spec.holes.filter {
            $0.stripID == strip && !taken.contains(board.worldPosition(for: $0))
        }
        func cost(_ hole: BreadboardHole) -> (Int, Int, Int) {
            let position = board.worldPosition(for: hole)
            let covered = bodies.contains { $0.covers(position) } ? 1 : 0
            return (covered, position.manhattanDistance(to: point), position.x)
        }
        guard let hole = free.min(by: { cost($0) < cost($1) }) else { return nil }
        taken.insert(board.worldPosition(for: hole))
        return .breadboardHole(breadboardID: board.id, holeID: hole.id)
    }

    private mutating func releaseHole(_ endpoint: PinEndpoint) {
        if case .breadboardHole(let id, let holeID) = endpoint,
           id == board.id,
           let point = board.worldPosition(forHoleID: holeID) {
            taken.remove(point)
        }
    }

    private func point(of endpoint: PinEndpoint, in components: [UUID: ComponentInstance]) -> GridPoint {
        switch endpoint {
        case .breadboardHole(_, let holeID):
            return board.worldPosition(forHoleID: holeID) ?? board.position
        case .componentPin(let id, let pinID):
            guard let component = components[id],
                  let pin = document.descriptor(for: component.typeID, catalog: catalog)?.pins.first(where: { $0.id == pinID }) else {
                return board.position
            }
            return component.worldPosition(for: pin)
        case .gridJunction(let point):
            return point
        }
    }

    private mutating func addWire(_ start: PinEndpoint, _ end: PinEndpoint, net: Int, color: WireColor) {
        let isJumper: Bool
        if case .breadboardHole = start, case .breadboardHole = end {
            isJumper = true
        } else {
            isJumper = false
        }
        pendingWires.append(PendingWire(
            start: start,
            end: end,
            net: net,
            color: color,
            routingStyle: isJumper ? .jumperCurved : .orthogonal
        ))
    }

    private mutating func resolveWires() {
        var matched: [Wire?] = Array(repeating: nil, count: pendingWires.count)

        // Reuse matching existing wires first so re-running layout keeps every wire ID intact.
        for (index, pending) in pendingWires.enumerated() {
            guard var spares = spareWires[pending.net], !spares.isEmpty else { continue }
            let matchIndex = spares.firstIndex {
                $0.start == pending.start && $0.end == pending.end
                    && $0.color == pending.color && $0.routingStyle == pending.routingStyle
                    && $0.waypoints.isEmpty
            } ?? spares.firstIndex {
                $0.start == pending.start && $0.end == pending.end
            } ?? spares.firstIndex {
                $0.start == pending.end && $0.end == pending.start
            }
            if let matchIndex {
                matched[index] = spares.remove(at: matchIndex)
                spareWires[pending.net] = spares
            }
        }

        // Keeping any remaining original wire IDs on the same net keeps probes and buses attached.
        wires = pendingWires.enumerated().map { index, pending in
            var original = matched[index]
            if original == nil, spareWires[pending.net]?.isEmpty == false {
                original = spareWires[pending.net]?.removeFirst()
            }
            return Wire(
                id: original?.id ?? UUID(),
                start: pending.start,
                end: pending.end,
                color: pending.color,
                routingStyle: pending.routingStyle,
                label: original?.label ?? ""
            )
        }
    }

    private mutating func signalColor(for net: Int) -> WireColor {
        if let color = signalColors[net] { return color }
        let chosen = spareWires[net]?.first?.color
        let cycle: [WireColor] = [.yellow, .green, .blue, .purple, .white, .cyan]
        let color: WireColor
        if let chosen, chosen != .red, chosen != .black {
            color = chosen
        } else {
            color = cycle[signalColors.count % cycle.count]
        }
        signalColors[net] = color
        return color
    }

    /// One pin for each separate connection a part needs: pins joined inside the part count once.
    private func terminals(of part: Part, onBoard: Bool) -> [(net: Int, pinID: String)] {
        let groups = SimulationStampRegistry.shared.model(for: part.descriptor.simulationModelID)?
            .internalPinGroups(part.descriptor) ?? []
        let wired = Set(document.wires.flatMap { [$0.start, $0.end] })
        func isWired(_ pinID: String) -> Bool {
            wired.contains(.componentPin(componentID: part.component.id, pinID: pinID))
        }
        var dropped: Set<String> = []
        if !onBoard {
            for group in groups {
                let keep = group.first(where: isWired) ?? group.first
                dropped.formUnion(group.filter { $0 != keep && !isWired($0) })
            }
        }
        return part.descriptor.pins.compactMap { pin in
            guard !dropped.contains(pin.id), let net = part.nets[pin.id] else { return nil }
            return (net, pin.id)
        }
    }

    private mutating func wire(placed: [Part], loose: [Part]) {
        var components: [UUID: ComponentInstance] = [:]
        var strips: [Int: [String]] = [:]
        var stripPins: [String: [PinEndpoint]] = [:]
        var pins: [Int: [PinEndpoint]] = [:]
        var order: [Int] = []
        var supplies: [Int] = []
        var ground = netlist.groundNet

        for part in loose where part.descriptor.category == .power {
            for pin in part.descriptor.pins {
                guard let net = part.nets[pin.id] else { continue }
                if ground == nil, pin.role == .ground { ground = net }
                if pin.role == .powerPositive, !supplies.contains(net) { supplies.append(net) }
            }
        }
        supplies.removeAll { $0 == ground }

        for part in placed + loose {
            components[part.component.id] = part.component
        }
        for part in placed {
            for terminal in terminals(of: part, onBoard: true) {
                guard let pin = part.descriptor.pins.first(where: { $0.id == terminal.pinID }),
                      let hole = board.hole(atWorldPoint: part.component.worldPosition(for: pin)) else { continue }
                if strips[terminal.net] == nil, pins[terminal.net] == nil { order.append(terminal.net) }
                if !strips[terminal.net, default: []].contains(hole.stripID) {
                    strips[terminal.net, default: []].append(hole.stripID)
                }
                stripPins[hole.stripID, default: []].append(
                    .componentPin(componentID: part.component.id, pinID: terminal.pinID)
                )
            }
        }
        for part in loose {
            for terminal in terminals(of: part, onBoard: false) {
                if strips[terminal.net] == nil, pins[terminal.net] == nil { order.append(terminal.net) }
                pins[terminal.net, default: []].append(.componentPin(componentID: part.component.id, pinID: terminal.pinID))
            }
        }

        var rails: [Int: [Rail]] = [:]
        if let ground { rails[ground] = [.topNegative, .bottomNegative] }
        if let supply = supplies.first { rails[supply] = [.topPositive] }
        if supplies.count > 1 {
            rails[supplies[1]] = [.bottomPositive]
        } else if let supply = supplies.first {
            rails[supply, default: []].append(.bottomPositive)
        }

        func column(_ strip: String) -> Int {
            board.spec.holes.first { $0.stripID == strip }?.localOffset.x ?? 0
        }

        // Power first, so the leads get the holes at the left end of the rails.
        for net in order where rails[net] != nil {
            let isGround = net == ground
            let color: WireColor = isGround ? .black : (net == supplies.first ? .red : .orange)
            let choices = rails[net] ?? []
            let netStrips = (strips[net] ?? []).sorted { column($0) < column($1) }
            let netPins = pins[net] ?? []
            // A single connection needs no rail.
            guard netStrips.count + netPins.count > 1 else { continue }

            var used: [Rail] = [choices[0]]
            var railAnchor: [Rail: PinEndpoint] = [:]
            var netAnchor: PinEndpoint?

            for strip in netStrips {
                // The nearer rail: lower rows drop to the bottom pair.
                let preferred = choices.count > 1 && strip.hasPrefix("lower") ? choices[1] : choices[0]
                let orderedRails = [preferred] + choices.filter { $0 != preferred }

                var chosenRail: Rail?
                var from: PinEndpoint?
                var tookFrom = false
                for candidate in orderedRails {
                    let near = GridPoint(
                        x: board.position.x + column(strip),
                        y: board.position.y + (candidate == choices[0] ? 2 : 16)
                    )
                    if let hole = takeHole(strip: candidate.rawValue, near: near) {
                        chosenRail = candidate
                        from = hole
                        tookFrom = true
                        break
                    }
                }
                if from == nil {
                    from = railAnchor[preferred] ?? netAnchor
                }
                guard let fromEndpoint = from else {
                    if let pinFallback = stripPins[strip]?.first {
                        netAnchor = pinFallback
                    }
                    continue
                }
                let toEndpoint = takeHole(strip: strip, near: point(of: fromEndpoint, in: components))
                    ?? stripPins[strip]?.first
                guard let toEndpoint else {
                    if tookFrom { releaseHole(fromEndpoint) }
                    continue
                }
                if let chosenRail {
                    if !used.contains(chosenRail) { used.append(chosenRail) }
                    railAnchor[chosenRail] = railAnchor[chosenRail] ?? fromEndpoint
                }
                netAnchor = netAnchor ?? toEndpoint
                if fromEndpoint != toEndpoint {
                    addWire(fromEndpoint, toEndpoint, net: net, color: color)
                } else if tookFrom {
                    releaseHole(fromEndpoint)
                }
            }
            for pin in netPins {
                let location = point(of: pin, in: components)
                var target: PinEndpoint?
                for candidate in [used[0]] + choices.filter({ $0 != used[0] }) {
                    if let hole = takeHole(strip: candidate.rawValue, near: GridPoint(x: board.position.x + 1, y: location.y)) {
                        if !used.contains(candidate) { used.append(candidate) }
                        railAnchor[candidate] = railAnchor[candidate] ?? hole
                        target = hole
                        break
                    }
                }
                let endpoint = target ?? railAnchor[used[0]] ?? netAnchor ?? netStrips.first.flatMap { stripPins[$0]?.first }
                if let endpoint, endpoint != pin {
                    addWire(pin, endpoint, net: net, color: color)
                }
                netAnchor = netAnchor ?? pin
            }
            if used.count > 1 {
                // Just past the last part, not at the far end of the board.
                let last = (bodies.map(\.maxX).max() ?? board.position.x) + 1
                let end = GridPoint(x: last, y: board.position.y)
                var tookTop = false
                let top: PinEndpoint?
                if let hole = takeHole(strip: used[0].rawValue, near: end) {
                    top = hole
                    tookTop = true
                } else {
                    top = railAnchor[used[0]]
                }
                let bottom = takeHole(strip: used[1].rawValue, near: GridPoint(x: end.x, y: end.y + 16))
                    ?? railAnchor[used[1]]
                if let top, let bottom, top != bottom {
                    addWire(top, bottom, net: net, color: color)
                } else if tookTop, let top {
                    releaseHole(top)
                }
            }
        }

        for net in order where rails[net] == nil {
            let netStrips = (strips[net] ?? []).sorted { column($0) < column($1) }
            let netPins = pins[net] ?? []
            guard netStrips.count + netPins.count > 1 else { continue }
            let color = signalColor(for: net)

            for (first, second) in zip(netStrips, netStrips.dropFirst()) {
                let toward = GridPoint(x: board.position.x + column(second), y: board.position.y + 9)
                var tookFrom = false
                let from: PinEndpoint?
                if let hole = takeHole(strip: first, near: toward) {
                    from = hole
                    tookFrom = true
                } else {
                    from = stripPins[first]?.first
                }
                guard let fromEndpoint = from else { continue }
                let toEndpoint = takeHole(strip: second, near: point(of: fromEndpoint, in: components))
                    ?? stripPins[second]?.first
                guard let toEndpoint else {
                    if tookFrom { releaseHole(fromEndpoint) }
                    continue
                }
                if fromEndpoint != toEndpoint {
                    addWire(fromEndpoint, toEndpoint, net: net, color: color)
                } else if tookFrom {
                    releaseHole(fromEndpoint)
                }
            }
            var previous: PinEndpoint?
            for pin in netPins {
                let location = point(of: pin, in: components)
                var target: PinEndpoint?
                let nearest = netStrips.sorted {
                    abs(board.position.x + column($0) - location.x) < abs(board.position.x + column($1) - location.x)
                }
                for strip in nearest where target == nil {
                    target = takeHole(strip: strip, near: location)
                }
                if target == nil, let fallbackStrip = nearest.first {
                    target = stripPins[fallbackStrip]?.first
                }
                if let target, target != pin {
                    addWire(pin, target, net: net, color: color)
                } else if let previous, previous != pin {
                    addWire(previous, pin, net: net, color: color)
                }
                previous = pin
            }
        }
        resolveWires()
    }

    // MARK: Net names

    /// One of each name per net, moved to a free hole beside a leg of that net.
    /// Floating labels (with no component pins on their net) are kept clear of the board and parts.
    private mutating func labels(for parts: [Part]) -> [NetLabel] {
        var seen: Set<String> = []
        var result: [NetLabel] = []
        let boardBottom = board.position.y + board.spec.gridSize.height
        let partBottom = parts.map { bounds(of: $0.component, $0.descriptor).box.maxY }.max() ?? boardBottom
        let unknownBottom = document.components
            .filter { document.descriptor(for: $0.typeID, catalog: catalog) == nil }
            .map(\.position.y)
            .max() ?? boardBottom
        let floatingY = max(boardBottom, partBottom, unknownBottom) + 3
        var floatingIndex = 0

        for label in document.netLabels {
            guard let name = label.netName else { continue }
            let key = NodeKey.point(scope: NetlistBuilder.rootScope, label.position)
            guard let net = netlist.netOfKey[key], seen.insert("\(net) \(name)").inserted else { continue }

            var home: GridPoint?
            var fallback: GridPoint?
            for part in parts {
                for pin in part.descriptor.pins where part.nets[pin.id] == net {
                    let location = part.component.worldPosition(for: pin)
                    fallback = fallback ?? location
                    if home == nil, let hole = board.hole(atWorldPoint: location),
                       let free = takeHole(strip: hole.stripID, near: location),
                       case .breadboardHole(_, let holeID) = free {
                        home = board.worldPosition(forHoleID: holeID)
                    }
                }
            }
            let position: GridPoint
            if let resolved = home ?? fallback {
                position = resolved
            } else {
                position = GridPoint(x: board.position.x + floatingIndex * 4, y: floatingY)
                floatingIndex += 1
            }
            var moved = label
            moved.position = position
            result.append(moved)
        }
        return result
    }
}
