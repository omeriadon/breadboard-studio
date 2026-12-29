import CircuitCore
import CircuitEngine
import Foundation

/// What the meter can tell about two probed points: which copper they share, the DC level
/// of each, and the resistance of the passive parts between them.
struct MeterCircuit {
    private enum Node: Hashable {
        case pin(UUID, String)
        case strip(UUID, String)
        case point(GridPoint)
        case ground
    }

    private struct Resistor {
        let a: Node
        let b: Node
        let ohms: Double
    }

    private let document: CircuitDocument
    private var parent: [Node: Node] = [:]

    /// Copper only: wires, breadboard strips, coincident pins and ground symbols.
    init(document: CircuitDocument) {
        self.document = document

        for wire in document.wires {
            if let a = node(for: wire.start), let b = node(for: wire.end) { connect(a, b) }
        }

        var points: Set<GridPoint> = []
        for wire in document.wires {
            for case .gridJunction(let point) in [wire.start, wire.end] { points.insert(point) }
        }
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else { continue }
            var railPin: [String: String] = [:]
            for pin in descriptor.pins {
                let position = component.worldPosition(for: pin)
                points.insert(position)
                connect(.pin(component.id, pin.id), .point(position))
                if component.typeID == "ground" { connect(.pin(component.id, pin.id), .ground) }
                // A development board's ground pins, and its same-voltage supply pins, are one net.
                guard descriptor.category == .boards, pin.role == .ground || pin.role == .powerPositive else { continue }
                let rail = pin.role == .ground ? "GND" : pin.label
                if let other = railPin[rail] {
                    connect(.pin(component.id, other), .pin(component.id, pin.id))
                } else {
                    railPin[rail] = pin.id
                }
            }
        }
        for point in points {
            for board in document.breadboards {
                if let hole = board.hole(atWorldPoint: point) {
                    connect(.point(point), .strip(board.id, hole.stripID))
                }
            }
        }
    }

    // MARK: - Voltage

    /// The solved DC level at `endpoint`, or `nil` if the point is floating or gone.
    mutating func voltage(at endpoint: PinEndpoint, in snapshot: SimulationSnapshot) -> Double? {
        guard let position = document.worldPosition(for: endpoint) else { return nil }
        if let volts = snapshot.nodeVoltages[position] { return volts }
        guard let target = node(for: endpoint) else { return nil }
        let root = find(target)
        // Bare junctions have no reading of their own; borrow one from the same copper.
        for component in document.components {
            for pin in document.descriptor(for: component.typeID)?.pins ?? [] where find(.pin(component.id, pin.id)) == root {
                if let volts = snapshot.nodeVoltages[component.worldPosition(for: pin)] { return volts }
            }
        }
        return nil
    }

    // MARK: - Resistance

    /// Ohms between two points with every source and semiconductor treated as open.
    /// Returns `nil` for an open circuit.
    func resistance(from red: PinEndpoint, to black: PinEndpoint) -> Double? {
        var circuit = self
        guard let a = circuit.node(for: red), let b = circuit.node(for: black) else { return nil }
        let resistors = circuit.addPassives()
        let start = circuit.find(a)
        let end = circuit.find(b)
        if start == end { return 0 }

        var links: [Node: [(Node, Double)]] = [:]
        for resistor in resistors {
            let x = circuit.find(resistor.a)
            let y = circuit.find(resistor.b)
            guard x != y else { continue }
            links[x, default: []].append((y, 1 / resistor.ohms))
            links[y, default: []].append((x, 1 / resistor.ohms))
        }

        var reached: Set<Node> = [start]
        var queue = [start]
        while let next = queue.popLast() {
            for (other, _) in links[next] ?? [] where reached.insert(other).inserted {
                queue.append(other)
            }
        }
        guard reached.contains(end) else { return nil }

        // Nodal analysis: 1 A into the red net, black net as reference, so V(red) is the resistance.
        let unknowns = Array(reached.subtracting([end]))
        let index = Dictionary(uniqueKeysWithValues: unknowns.enumerated().map { ($1, $0) })
        let count = unknowns.count
        var matrix = [[Double]](repeating: [Double](repeating: 0, count: count + 1), count: count)
        for (row, node) in unknowns.enumerated() {
            for (other, conductance) in links[node] ?? [] {
                matrix[row][row] += conductance
                if let column = index[other] { matrix[row][column] -= conductance }
            }
        }
        guard let source = index[start] else { return nil }
        matrix[source][count] = 1

        for column in 0..<count {
            guard let pivot = (column..<count).max(by: { abs(matrix[$0][column]) < abs(matrix[$1][column]) }),
                  matrix[pivot][column] != 0 else { return nil }
            matrix.swapAt(column, pivot)
            for row in 0..<count where row != column {
                let factor = matrix[row][column] / matrix[column][column]
                guard factor != 0 else { continue }
                for k in column...count { matrix[row][k] -= factor * matrix[column][k] }
            }
        }
        return matrix[source][count] / matrix[source][source]
    }

    /// Unions the parts that are dead shorts and returns the ones with resistance.
    private mutating func addPassives() -> [Resistor] {
        var resistors: [Resistor] = []
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID) else { continue }
            func value(_ key: String) -> PropertyValue? {
                component.properties[key] ?? descriptor.defaultPropertyMap[key]
            }
            func pin(_ id: String) -> Node { .pin(component.id, id) }
            func resistor(_ a: String, _ b: String, _ ohms: Double) {
                resistors.append(Resistor(a: pin(a), b: pin(b), ohms: max(ohms, 1e-3)))
            }
            func isOn(_ key: String, _ fallback: Bool) -> Bool { value(key)?.boolValue ?? fallback }

            switch descriptor.simulationModelID {
            case "resistor":
                resistor("a", "b", value("resistance")?.doubleValue ?? 1000)
            case "potentiometer":
                let total = value("resistance")?.doubleValue ?? 10_000
                let position = value("wiper")?.doubleValue ?? 0.5
                resistor("a", "wiper", total * position)
                resistor("wiper", "b", total * (1 - position))
            case "buzzer":
                resistor("pos", "neg", value("resistance")?.doubleValue ?? 150)
            case "dc_motor":
                resistor("pos", "neg", value("resistance")?.doubleValue ?? 12)
            case "fuse":
                if !isOn("blown", false) { connect(pin("a"), pin("b")) }
            case "inductor":
                connect(pin("a"), pin("b"))
            case "switch_spst":
                if isOn("closed", false) { connect(pin("a"), pin("b")) }
            case "switch_spdt":
                connect(pin("com"), pin((value("position")?.stringValue ?? "A") == "A" ? "a" : "b"))
            case "dip_switch_4":
                for n in 1...4 where isOn("sw\(n)", n == 1) { connect(pin("a\(n)"), pin("b\(n)")) }
            default:
                break
            }
        }
        return resistors
    }

    // MARK: - Union-Find

    private func node(for endpoint: PinEndpoint) -> Node? {
        switch endpoint {
        case .componentPin(let componentID, let pinID):
            return document.component(id: componentID) == nil ? nil : .pin(componentID, pinID)
        case .breadboardHole(let breadboardID, let holeID):
            return document.breadboard(id: breadboardID)?.spec.holeByID[holeID]
                .map { .strip(breadboardID, $0.stripID) }
        case .gridJunction(let point):
            return .point(point)
        }
    }

    private mutating func find(_ node: Node) -> Node {
        guard let next = parent[node], next != node else { return node }
        let root = find(next)
        parent[node] = root
        return root
    }

    private mutating func connect(_ a: Node, _ b: Node) {
        let rootA = find(a)
        let rootB = find(b)
        if rootA != rootB { parent[rootA] = rootB }
    }
}

extension CircuitDocument {
    /// Short human name for a probed point, e.g. "R1 · pin 2" or "BB1 · A12".
    func probeDescription(_ endpoint: PinEndpoint) -> String {
        switch endpoint {
        case .componentPin(let componentID, let pinID):
            guard let component = component(id: componentID) else { return "Removed part" }
            let pin = descriptor(for: component.typeID)?.pins.first { $0.id == pinID }
            return "\(component.label) · \(pin?.label ?? pinID)"
        case .breadboardHole(let breadboardID, let holeID):
            guard let board = breadboard(id: breadboardID) else { return "Removed board" }
            return "\(board.label) · \(holeID)"
        case .gridJunction(let point):
            return "Junction (\(point.x), \(point.y))"
        }
    }
}
