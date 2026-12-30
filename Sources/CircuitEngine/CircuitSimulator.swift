import Foundation
import CircuitCore

/// Modified Nodal Analysis simulator with Newton-Raphson iteration and backward-Euler transients.
///
/// Every source is stamped as a Norton equivalent, so the unknowns are just the net voltages.
public final class CircuitSimulator {
    private static let gmin = 1e-11
    private static let maxIterations = 25
    private static let historyLimit = 400

    private var time = 0.0
    private var states: [UUID: ComponentState] = [:]
    private var lastVoltages: [NodeKey: Double] = [:]
    private var history: [OscilloscopeSample] = []
    /// The stamps of the last solution, kept for small-signal analysis.
    private(set) var linearization: Linearization?

    public init() {}

    public func reset() {
        time = 0
        states = [:]
        lastVoltages = [:]
        history = []
    }

    /// Advances the transient simulation by `dt` seconds.
    public func step(document: CircuitDocument, dt: Double = 1.0 / 60.0, catalog: ComponentCatalog = .shared) -> SimulationSnapshot {
        let step = max(dt, 1e-9)
        time += step
        return solve(document: document, catalog: catalog, dt: step, isDC: false)
    }

    /// DC operating point at t = 0. Does not disturb the transient state.
    public func solveDC(document: CircuitDocument, catalog: ComponentCatalog = .shared) -> SimulationSnapshot {
        let scratch = CircuitSimulator()
        return scratch.solve(document: document, catalog: catalog, dt: 1, isDC: true)
    }

    /// The DC operating point together with the linearised parts around it.
    static func operatingPoint(document: CircuitDocument, catalog: ComponentCatalog) -> Linearization? {
        let scratch = CircuitSimulator()
        _ = scratch.solve(document: document, catalog: catalog, dt: 1, isDC: true)
        return scratch.linearization
    }

    // MARK: - Solve

    struct Linearization {
        var netlist: Netlist
        var nodeOfNet: [Int?]
        var nodeCount: Int
        var elements: [Element]
    }

    struct Element {
        var flat: FlatComponent
        var model: ComponentSimulationModel
        var context: StampContext
    }

    private func solve(document: CircuitDocument, catalog: ComponentCatalog, dt: Double, isDC: Bool) -> SimulationSnapshot {
        var builder = NetlistBuilder(document: document, catalog: catalog)
        let netlist = builder.build()
        var diagnostics = netlist.diagnostics

        let models = netlist.components.map { SimulationStampRegistry.shared.model(for: $0.descriptor.simulationModelID) }
        let groundNet = netlist.groundNet ?? fallbackGround(netlist, models, &diagnostics)

        // Nets -> matrix indices; ground is eliminated (nil).
        var nodeOfNet = [Int?](repeating: nil, count: netlist.netCount)
        var nodeCount = 0
        for net in 0..<netlist.netCount where net != groundNet {
            nodeOfNet[net] = nodeCount
            nodeCount += 1
        }

        var voltages = [Double](repeating: 0, count: nodeCount)
        for (key, net) in netlist.netOfKey {
            if let node = nodeOfNet[net], let previous = lastVoltages[key] { voltages[node] = previous }
        }

        // Count pins and wires per net, to tell dangling pins from connected ones.
        var usersPerNet = [Int](repeating: 0, count: netlist.netCount)
        for key in netlist.netOfKey.keys {
            switch key {
            case .pin, .ground: usersPerNet[netlist.netOfKey[key]!] += 1
            default: break
            }
        }

        var elements: [Element] = []
        for (index, flat) in netlist.components.enumerated() {
            guard let model = models[index] else {
                diagnostics.append(.make(.warning, "\(flat.instance.label): no simulation model “\(flat.descriptor.simulationModelID)”.", flat.ownerID))
                continue
            }
            var nodes: [String: Int?] = [:]
            var wired: Set<String> = []
            for pin in flat.descriptor.pins {
                guard let net = netlist.net(flat.instance.id, pin.id) else { continue }
                nodes[pin.id] = .some(nodeOfNet[net])
                if usersPerNet[net] > 1 { wired.insert(pin.id) }
            }
            let context = StampContext(
                component: flat.instance,
                descriptor: flat.descriptor,
                dt: dt,
                time: time,
                isDC: isDC,
                state: states[flat.instance.id] ?? [:],
                nodes: nodes,
                wiredPins: wired
            )
            elements.append(Element(flat: flat, model: model, context: context))
        }

        var converged = false
        // A second pass runs only when something (e.g. a fuse) changes state after solving.
        for _ in 0..<4 {
            converged = iterate(&elements, &voltages)
            var changed = false
            for i in elements.indices where elements[i].model.postSolve(&elements[i].context) {
                changed = true
            }
            if InfraredLink.couple(&elements) {
                changed = true
            }
            if !changed { break }
        }
        if !converged {
            diagnostics.append(.make(.warning, "The solver did not fully converge; readings are approximate."))
        }

        linearization = Linearization(netlist: netlist, nodeOfNet: nodeOfNet, nodeCount: nodeCount, elements: elements)

        // Telemetry
        var telemetry: [UUID: ComponentTelemetry] = [:]
        var pinInjections: [NodeKey: Double] = [:]
        var totalPower = 0.0
        var probes: [UUID: Double] = [:]
        for i in elements.indices {
            let flat = elements[i].flat
            let model = elements[i].model

            // Current each pin pushes into its net.
            for pin in flat.descriptor.pins {
                pinInjections[.pin(flat.instance.id, pin.id), default: 0] -= elements[i].context.pinCurrent(pin.id)
            }

            var reading = model.telemetry(&elements[i].context)
            for pin in flat.descriptor.pins {
                reading.pinVoltages[pin.id] = elements[i].context.voltage(pin.id)
            }
            states[flat.instance.id] = elements[i].context.state
            if model.isPowerSource { totalPower += max(reading.power, 0) }
            if model.modelID == "oscilloscope_probe" { probes[flat.ownerID] = reading.voltageDrop }
            report(reading, for: flat, model: model, into: &diagnostics)
            for problem in model.problems(elements[i].context) {
                diagnostics.append(.make(.warning, "\(flat.instance.label): \(problem).", flat.ownerID))
            }

            if flat.ownerID == flat.instance.id {
                telemetry[flat.ownerID] = reading
            } else {
                var total = telemetry[flat.ownerID] ?? ComponentTelemetry()
                total.power += reading.power
                total.isOvercurrent = total.isOvercurrent || reading.isOvercurrent
                total.isBlown = total.isBlown || reading.isBlown
                total.isActive = total.isActive || reading.isActive
                total.brightness = max(total.brightness, reading.brightness)
                telemetry[flat.ownerID] = total
            }
        }

        func voltage(ofNet net: Int) -> Double { nodeOfNet[net].map { voltages[$0] } ?? 0 }

        for (instance, descriptor) in netlist.subcircuitInstances {
            var total = telemetry[instance.id] ?? ComponentTelemetry()
            for pin in descriptor.pins {
                if let net = netlist.net(instance.id, pin.id) { total.pinVoltages[pin.id] = voltage(ofNet: net) }
            }
            telemetry[instance.id] = total
        }

        // Node voltages by world position (top-level pins, junctions and breadboard holes).
        var nodeVoltages: [GridPoint: Double] = [:]
        for board in document.breadboards {
            var netOfStrip: [String: Int] = [:]
            for (key, net) in netlist.netOfKey {
                if case let .strip(scope, id, stripID) = key, scope == NetlistBuilder.rootScope, id == board.id {
                    netOfStrip[stripID] = net
                }
            }
            for hole in board.spec.holes {
                if let net = netOfStrip[hole.stripID] { nodeVoltages[board.worldPosition(for: hole)] = voltage(ofNet: net) }
            }
        }
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else { continue }
            for pin in descriptor.pins {
                if let net = netlist.net(component.id, pin.id) {
                    nodeVoltages[component.worldPosition(for: pin)] = voltage(ofNet: net)
                }
            }
        }

        let wireCurrents = wireCurrents(netlist, pinInjections)
        var wireTelemetry: [UUID: WireTelemetry] = [:]
        for wire in netlist.wires {
            guard let net = netlist.netOfKey[wire.start] else { continue }
            wireTelemetry[wire.id] = WireTelemetry(voltage: voltage(ofNet: net), current: wireCurrents[wire.id] ?? 0)
        }

        lastVoltages = netlist.netOfKey.mapValues { voltage(ofNet: $0) }

        if !probes.isEmpty && !isDC {
            history.append(OscilloscopeSample(time: time, values: probes))
            if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
        }

        return SimulationSnapshot(
            time: time,
            nodeVoltages: nodeVoltages,
            componentTelemetry: telemetry,
            wireTelemetry: wireTelemetry,
            oscilloscopeHistory: history,
            diagnostics: diagnostics,
            totalPowerWatts: totalPower,
            isConverged: converged
        )
    }

    /// Newton-Raphson loop. Returns whether it converged.
    private func iterate(_ elements: inout [Element], _ voltages: inout [Double]) -> Bool {
        let n = voltages.count
        for _ in 0..<Self.maxIterations {
            var a = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
            var b = [Double](repeating: 0, count: n)
            // Index n stands for ground while looking for floating islands.
            var islands = UnionFind()
            for _ in 0...n { _ = islands.makeSet() }
            var needsIteration = false

            for i in elements.indices {
                elements[i].context.voltages = voltages
                elements[i].context.stamps.removeAll(keepingCapacity: true)
                elements[i].context.needsIteration = false
                elements[i].model.stamp(&elements[i].context)
                needsIteration = needsIteration || elements[i].context.needsIteration

                for entry in elements[i].context.stamps {
                    switch entry.stamp {
                    case let .conductance(p, q, g):
                        if let p { a[p][p] += g }
                        if let q { a[q][q] += g }
                        if let p, let q { a[p][q] -= g; a[q][p] -= g }
                        if g > 0 { islands.union(p ?? n, q ?? n) }
                    case let .current(p, q, amps):
                        if let p { b[p] -= amps }
                        if let q { b[q] += amps }
                    case let .transconductance(p, q, cp, cn, gm):
                        for (row, sign) in [(p, 1.0), (q, -1.0)] {
                            guard let row else { continue }
                            if let cp { a[row][cp] += sign * gm }
                            if let cn { a[row][cn] -= sign * gm }
                        }
                        // A controlled source referenced to ground drives its node.
                        if p == nil && gm != 0 { islands.union(q ?? n, n) }
                    }
                }
            }

            // Tie each floating island to 0 V at one node; no current can flow through a single tie.
            for node in 0..<n {
                a[node][node] += Self.gmin
                if islands.find(node) != islands.find(n) {
                    a[node][node] += 1e-3
                    islands.union(node, n)
                }
            }

            let next = LinearSolver.solve(&a, &b).map { $0.isFinite ? $0 : 0 }
            var settled = true
            for i in 0..<n where abs(next[i] - voltages[i]) > 1e-6 + 1e-6 * abs(next[i]) {
                settled = false
                break
            }
            voltages = next
            for i in elements.indices { elements[i].context.voltages = voltages }
            if settled && !needsIteration { return true }
        }
        return false
    }

    private func fallbackGround(
        _ netlist: Netlist,
        _ models: [ComponentSimulationModel?],
        _ diagnostics: inout [SimulationDiagnostic]
    ) -> Int? {
        for (flat, model) in zip(netlist.components, models) {
            guard let pin = model?.referencePinID(flat.descriptor),
                  let net = netlist.net(flat.instance.id, pin) else { continue }
            diagnostics.append(.make(.info, "No ground symbol: using the negative terminal of \(flat.instance.label) as 0 V.", flat.ownerID))
            return net
        }
        return nil
    }

    private func report(
        _ reading: ComponentTelemetry,
        for flat: FlatComponent,
        model: ComponentSimulationModel,
        into diagnostics: inout [SimulationDiagnostic]
    ) {
        let label = flat.instance.label
        if reading.isBlown {
            diagnostics.append(.make(.error, "\(label) is blown.", flat.ownerID))
        }
        if reading.isOvercurrent {
            let message: String
            switch model.modelID {
            case "resistor": message = "\(label) exceeds its power rating."
            case "voltage_source", "function_generator": message = "\(label) is supplying very high current. Check for a short circuit."
            default: message = "\(label) exceeds its current rating."
            }
            diagnostics.append(.make(.warning, message, flat.ownerID))
        }
    }

    /// Estimates wire currents from a spanning tree of each net: the current in a tree edge equals
    /// the sum of pin currents beyond it. Copper links are preferred; redundant wires carry 0.
    private func wireCurrents(_ netlist: Netlist, _ injections: [NodeKey: Double]) -> [UUID: Double] {
        var index: [NodeKey: Int] = [:]
        var keys: [NodeKey] = []
        var sets = UnionFind()
        var adjacency: [[(to: Int, wire: UUID?, forward: Bool)]] = []

        func id(_ key: NodeKey) -> Int {
            if let i = index[key] { return i }
            let i = sets.makeSet()
            index[key] = i
            keys.append(key)
            adjacency.append([])
            return i
        }
        func add(_ a: NodeKey, _ b: NodeKey, _ wire: UUID?) {
            let i = id(a), j = id(b)
            guard sets.union(i, j) else { return }
            adjacency[i].append((j, wire, true))
            adjacency[j].append((i, wire, false))
        }
        for (a, b) in netlist.links { add(a, b, nil) }
        for wire in netlist.wires { add(wire.start, wire.end, wire.id) }

        var result: [UUID: Double] = [:]
        var visited = [Bool](repeating: false, count: keys.count)
        // Root at ground first, so any return current drains there.
        let roots = (index[.ground].map { [$0] } ?? []) + Array(keys.indices)
        for root in roots where !visited[root] {
            var order: [(node: Int, parent: Int, wire: UUID?, forward: Bool)] = [(root, -1, nil, true)]
            visited[root] = true
            var head = 0
            while head < order.count {
                let node = order[head].node
                head += 1
                for edge in adjacency[node] where !visited[edge.to] {
                    visited[edge.to] = true
                    order.append((edge.to, node, edge.wire, edge.forward))
                }
            }
            var subtree: [Int: Double] = [:]
            for entry in order.reversed() where entry.parent >= 0 {
                let total = subtree[entry.node, default: 0] + (injections[keys[entry.node]] ?? 0)
                subtree[entry.parent, default: 0] += total
                // `total` flows from the child toward the parent; `forward` means start = parent.
                if let wire = entry.wire { result[wire] = entry.forward ? -total : total }
            }
        }
        return result
    }
}
