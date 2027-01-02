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

        // Parts no breadboard can hold are found first, so they do not force a bigger board.
        reset(board: BreadboardInstance(kind: .half400, label: "BB1", position: .zero))
        unfit = onBoard.filter { placement(for: $0, spaced: false) == nil }
        let unfitIDs = Set(unfit.map(\.component.id))
        onBoard = ordered(onBoard.filter { !unfitIDs.contains($0.component.id) }, sources: sources)

        let origin = layoutOrigin()
        let sourceWidth = sources.map { bounds(of: $0.component, $0.descriptor).width }.max() ?? 0
        let boardPosition = GridPoint(x: origin.x + (sources.isEmpty ? 0 : sourceWidth + 4), y: origin.y)

        var placed: [Part] = []
        let boards = candidateBoards(at: boardPosition)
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
        let theme = document.breadboards.first?.colorTheme ?? "Classic Ivory"
        return [
            BreadboardInstance(kind: .half400, label: "BB1", position: position, colorTheme: theme),
            BreadboardInstance(kind: .full830, label: "BB1", position: position, colorTheme: theme),
            BreadboardInstance(kind: .custom, label: "BB1", position: position, colorTheme: theme, customColumns: 100)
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
        // Keeping the original wire's ID keeps probes and buses that point at it.
        var original: Wire?
        if spareWires[net]?.isEmpty == false {
            original = spareWires[net]?.removeFirst()
        }
        wires.append(Wire(
            id: original?.id ?? UUID(),
            start: start,
            end: end,
            color: color,
            routingStyle: isJumper ? .jumperCurved : .orthogonal,
            label: original?.label ?? ""
        ))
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
            for strip in netStrips {
                // The nearer rail: lower rows drop to the bottom pair.
                let rail = choices.count > 1 && strip.hasPrefix("lower") ? choices[1] : choices[0]
                if !used.contains(rail) { used.append(rail) }
                let near = GridPoint(x: board.position.x + column(strip), y: board.position.y + (rail == choices[0] ? 2 : 16))
                if let from = takeHole(strip: rail.rawValue, near: near),
                   let to = takeHole(strip: strip, near: point(of: from, in: components)) {
                    addWire(from, to, net: net, color: color)
                }
            }
            for pin in netPins {
                let location = point(of: pin, in: components)
                if let hole = takeHole(strip: used[0].rawValue, near: GridPoint(x: board.position.x + 1, y: location.y)) {
                    addWire(pin, hole, net: net, color: color)
                }
            }
            if used.count > 1 {
                // Just past the last part, not at the far end of the board.
                let last = (bodies.map(\.maxX).max() ?? board.position.x) + 1
                let end = GridPoint(x: last, y: board.position.y)
                if let top = takeHole(strip: used[0].rawValue, near: end),
                   let bottom = takeHole(strip: used[1].rawValue, near: GridPoint(x: end.x, y: end.y + 16)) {
                    addWire(top, bottom, net: net, color: color)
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
                if let from = takeHole(strip: first, near: toward),
                   let to = takeHole(strip: second, near: point(of: from, in: components)) {
                    addWire(from, to, net: net, color: color)
                }
            }
            var previous: PinEndpoint?
            for pin in netPins {
                let location = point(of: pin, in: components)
                var hole: PinEndpoint?
                let nearest = netStrips.sorted {
                    abs(board.position.x + column($0) - location.x) < abs(board.position.x + column($1) - location.x)
                }
                for strip in nearest where hole == nil {
                    hole = takeHole(strip: strip, near: location)
                }
                if let hole {
                    addWire(pin, hole, net: net, color: color)
                } else if let previous {
                    addWire(previous, pin, net: net, color: color)
                }
                previous = pin
            }
        }
    }

    // MARK: Net names

    /// One of each name per net, moved to a free hole beside a leg of that net.
    private mutating func labels(for parts: [Part]) -> [NetLabel] {
        var seen: Set<String> = []
        var result: [NetLabel] = []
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
            guard let position = home ?? fallback else { continue }
            var moved = label
            moved.position = position
            result.append(moved)
        }
        return result
    }
}
