import Foundation
import CircuitCore

/// Modified Nodal Analysis simulator with Newton-Raphson iteration.
///
/// Every source is stamped as a Norton equivalent, so the unknowns are just the net voltages.
/// Transients are integrated with the trapezoidal rule over adaptive substeps, logic changes go
/// through an event queue, and a solution is accepted only when both the voltage step and the
/// Kirchhoff current residual are small.
public final class CircuitSimulator {
    private static let gmin = 1e-12
    private static let maxIterations = 100
    private static let maxDeltaCycles = 256
    private static let historyLimit = 400
    /// Distance from a source edge to the substeps either side of it.
    private static let edgeGuard = 1e-7

    public var options: SimulationOptions

    private var time = 0.0
    private var states: [UUID: ComponentState] = [:]
    private var lastVoltages: [NodeKey: Double] = [:]
    private var history: [OscilloscopeSample] = []
    /// The circuit of the last step, to notice switches, edits and rewiring.
    private var lastCircuit: ElectricalCircuit?
    /// The next step must not rely on the previous current through capacitors and inductors.
    private var isDiscontinuous = true
    /// The slopes of the integrated values over the last substep, which the next call carries on from.
    private var lastRates: [String: Double] = [:]
    /// The stamps of the last solution, kept for small-signal analysis.
    private(set) var linearization: Linearization?

    /// Cached netlist and precomputed topology tables, reused across frames when the circuit is unchanged.
    private var preparedNetlist: PreparedNetlist?
    /// Reusable flat row-major MNA matrix (`n * n`) and solver scratch buffers.
    private var matrixBuffer: [Double] = []
    private var rhsBuffer: [Double] = []
    private var solutionBuffer: [Double] = []
    private var singularBuffer: [Int] = []
    private var islandsBuffer = UnionFind()

    public init(options: SimulationOptions = SimulationOptions()) {
        self.options = options
    }

    public func reset() {
        time = 0
        states = [:]
        lastVoltages = [:]
        history = []
        lastCircuit = nil
        isDiscontinuous = true
        lastRates = [:]
        preparedNetlist = nil
    }

    /// Advances the transient simulation by `dt` seconds.
    public func step(document: CircuitDocument, dt: Double = 1.0 / 60.0, catalog: ComponentCatalog = .shared) -> SimulationSnapshot {
        solve(document: document, catalog: catalog, dt: max(dt, 1e-9), isDC: false)
    }

    /// DC operating point at t = 0. Does not disturb the transient state.
    public func solveDC(document: CircuitDocument, catalog: ComponentCatalog = .shared) -> SimulationSnapshot {
        let scratch = CircuitSimulator(options: options)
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

    private struct IterationResult {
        var converged: Bool
        var singular: [Int]
    }

    /// Brightness-like readings averaged over the substeps, so switching faster than a frame reads as dimming.
    private struct Averages {
        var duration = 0.0
        var brightness = 0.0
        var rgb = (0.0, 0.0, 0.0)
        var segments: [String: Double] = [:]
        var motorRPM = 0.0
        var isActive = false

        mutating func add(_ reading: ComponentTelemetry, weight: Double) {
            duration += weight
            brightness += reading.brightness * weight
            rgb.0 += reading.rgbBrightness.r * weight
            rgb.1 += reading.rgbBrightness.g * weight
            rgb.2 += reading.rgbBrightness.b * weight
            for (key, value) in reading.segmentBrightness {
                segments[key, default: 0] += value * weight
            }
            motorRPM += reading.motorRPM * weight
            isActive = isActive || reading.isActive
        }

        func apply(to reading: inout ComponentTelemetry) {
            guard duration > 0 else {
                return
            }
            reading.brightness = brightness / duration
            reading.rgbBrightness = (rgb.0 / duration, rgb.1 / duration, rgb.2 / duration)
            reading.segmentBrightness = segments.mapValues { $0 / duration }
            reading.motorRPM = motorRPM / duration
            reading.isActive = isActive
        }
    }

    /// What decides the currents: the parts, their values and which pins are joined. Moving a part or
    /// redrawing a wire leaves it equal.
    private struct ElectricalCircuit: Equatable {
        private struct Part: Equatable {
            var id: UUID
            var typeID: String
            var properties: [String: PropertyValue]
            /// Nets numbered in the order they are met, as the netlist's own numbers can change freely.
            var nets: [Int?]
        }

        private var parts: [Part] = []
        private var ground: Int?

        init(_ netlist: Netlist) {
            var numbers: [Int: Int] = [:]
            for flat in netlist.components {
                let nets = flat.descriptor.pins.map { pin -> Int? in
                    guard let net = netlist.net(flat.instance.id, pin.id) else { return nil }
                    let number = numbers[net] ?? numbers.count
                    numbers[net] = number
                    return number
                }
                parts.append(Part(
                    id: flat.instance.id, typeID: flat.instance.typeID,
                    properties: flat.instance.properties, nets: nets
                ))
            }
            ground = netlist.groundNet.flatMap { numbers[$0] }
        }
    }

    private struct ElementTemplate {
        var flat: FlatComponent
        var model: ComponentSimulationModel
        var nodes: [String: Int?]
        var wiredPins: Set<String>
    }

    private struct WireNetwork {
        struct Group {
            var unknowns: [Int]
            /// Row-major Laplacian of the wires between the unknown nodes.
            var matrix: [Double]
        }
        var nodeOfKey: [NodeKey: Int]
        var groups: [Group]
        var ends: [(id: UUID, start: Int, end: Int)]
    }

    private struct PreparedNetlist {
        var catalogID: ObjectIdentifier
        var components: [ComponentInstance]
        var wires: [Wire]
        var breadboards: [BreadboardInstance]
        var subcircuits: [SubcircuitDefinition]
        var customParts: [CustomPartDefinition]
        var netLabels: [NetLabel]

        var netlist: Netlist
        var baseDiagnostics: [SimulationDiagnostic]
        var nodeOfNet: [Int?]
        var nodeCount: Int
        var usersPerNet: [Int]
        var elementTemplates: [ElementTemplate]
        var breadboardHoleNets: [(point: GridPoint, net: Int)]
        var componentPinNets: [(point: GridPoint, net: Int)]
        var wireNetwork: WireNetwork

        func matches(_ document: CircuitDocument, catalog: ComponentCatalog) -> Bool {
            catalogID == ObjectIdentifier(catalog)
                && components == document.components
                && wires == document.wires
                && breadboards == document.breadboards
                && subcircuits == document.subcircuits
                && customParts == document.customParts
                && netLabels == document.netLabels
        }
    }

    private func prepareNetlist(document: CircuitDocument, catalog: ComponentCatalog) -> (prepared: PreparedNetlist, wasCached: Bool) {
        if let cached = preparedNetlist, cached.matches(document, catalog: catalog) {
            return (cached, true)
        }

        var builder = NetlistBuilder(document: document, catalog: catalog)
        let netlist = builder.build()
        var baseDiagnostics = netlist.diagnostics

        let models = netlist.components.map { SimulationStampRegistry.shared.model(for: $0.descriptor.simulationModelID) }
        let groundNet = netlist.groundNet ?? fallbackGround(netlist, models, &baseDiagnostics)

        // Nets -> matrix indices; ground is eliminated (nil).
        var nodeOfNet = [Int?](repeating: nil, count: netlist.netCount)
        var nodeCount = 0
        for net in 0..<netlist.netCount where net != groundNet {
            nodeOfNet[net] = nodeCount
            nodeCount += 1
        }

        // Count pins and wires per net, to tell dangling pins from connected ones.
        var usersPerNet = [Int](repeating: 0, count: netlist.netCount)
        for (key, net) in netlist.netOfKey {
            switch key {
            case .pin, .ground: usersPerNet[net] += 1
            default: break
            }
        }

        var elementTemplates: [ElementTemplate] = []
        elementTemplates.reserveCapacity(netlist.components.count)
        for (index, flat) in netlist.components.enumerated() {
            guard let model = models[index] else {
                baseDiagnostics.append(.make(.warning, "\(flat.instance.label): no simulation model “\(flat.descriptor.simulationModelID)”.", flat.ownerID))
                continue
            }
            var nodes: [String: Int?] = [:]
            nodes.reserveCapacity(flat.descriptor.pins.count)
            var wired: Set<String> = []
            for pin in flat.descriptor.pins {
                guard let net = netlist.net(flat.instance.id, pin.id) else { continue }
                nodes[pin.id] = .some(nodeOfNet[net])
                if usersPerNet[net] > 1 { wired.insert(pin.id) }
            }
            elementTemplates.append(ElementTemplate(flat: flat, model: model, nodes: nodes, wiredPins: wired))
        }

        var breadboardHoleNets: [(point: GridPoint, net: Int)] = []
        for board in document.breadboards {
            var netOfStrip: [String: Int] = [:]
            for (key, net) in netlist.netOfKey {
                if case let .strip(scope, id, stripID) = key, scope == NetlistBuilder.rootScope, id == board.id {
                    netOfStrip[stripID] = net
                }
            }
            if !netOfStrip.isEmpty {
                for hole in board.spec.holes {
                    if let net = netOfStrip[hole.stripID] {
                        breadboardHoleNets.append((board.worldPosition(for: hole), net))
                    }
                }
            }
        }

        var componentPinNets: [(point: GridPoint, net: Int)] = []
        for component in document.components {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else { continue }
            for pin in descriptor.pins {
                if let net = netlist.net(component.id, pin.id) {
                    componentPinNets.append((component.worldPosition(for: pin), net))
                }
            }
        }

        let wireNetwork = buildWireNetwork(netlist)

        let prepared = PreparedNetlist(
            catalogID: ObjectIdentifier(catalog),
            components: document.components,
            wires: document.wires,
            breadboards: document.breadboards,
            subcircuits: document.subcircuits,
            customParts: document.customParts,
            netLabels: document.netLabels,
            netlist: netlist,
            baseDiagnostics: baseDiagnostics,
            nodeOfNet: nodeOfNet,
            nodeCount: nodeCount,
            usersPerNet: usersPerNet,
            elementTemplates: elementTemplates,
            breadboardHoleNets: breadboardHoleNets,
            componentPinNets: componentPinNets,
            wireNetwork: wireNetwork
        )
        preparedNetlist = prepared
        return (prepared, false)
    }

    private func solve(document: CircuitDocument, catalog: ComponentCatalog, dt: Double, isDC: Bool) -> SimulationSnapshot {
        let (prepared, wasCached) = prepareNetlist(document: document, catalog: catalog)
        let netlist = prepared.netlist
        var diagnostics = prepared.baseDiagnostics
        let nodeOfNet = prepared.nodeOfNet
        let nodeCount = prepared.nodeCount
        let usersPerNet = prepared.usersPerNet

        var voltages = [Double](repeating: 0, count: nodeCount)
        if !lastVoltages.isEmpty {
            for (key, net) in netlist.netOfKey {
                if let node = nodeOfNet[net], let previous = lastVoltages[key] { voltages[node] = previous }
            }
        }

        var elements: [Element] = []
        elements.reserveCapacity(prepared.elementTemplates.count)
        for template in prepared.elementTemplates {
            let existingState = states[template.flat.instance.id]
            var context = StampContext(
                component: template.flat.instance,
                descriptor: template.flat.descriptor,
                dt: dt,
                time: time + dt,
                isDC: isDC,
                state: existingState ?? [:],
                nodes: template.nodes,
                wiredPins: template.wiredPins
            )
            context.isInitialising = existingState == nil
            elements.append(Element(flat: template.flat, model: template.model, context: context))
        }

        if !wasCached {
            let circuit = ElectricalCircuit(netlist)
            if circuit != lastCircuit {
                isDiscontinuous = true
            }
            lastCircuit = circuit
        }

        var problemsFound = SolveProblems()
        var averages = [Averages](repeating: Averages(), count: elements.count)
        var probeSamples: [OscilloscopeSample] = []
        if isDC {
            let result = settle(&elements, &voltages, &problemsFound)
            problemsFound.note(result)
        } else {
            run(&elements, &voltages, dt: dt, problems: &problemsFound, averages: &averages, samples: &probeSamples)
        }
        let converged = !problemsFound.failed
        if !converged {
            diagnostics.append(.make(.warning, "The solver did not fully converge; readings are approximate."))
        }
        if problemsFound.oscillating {
            diagnostics.append(.make(.warning, "Logic outputs keep toggling without settling. Check for a feedback loop."))
        }
        if problemsFound.underResolved {
            diagnostics.append(.make(.warning, "A source is too fast to simulate accurately at this speed. Lower the simulation speed or its frequency."))
        }
        for node in problemsFound.singular.sorted() {
            diagnostics.append(.make(.error, "Singular matrix at \(name(ofNode: node, netlist, nodeOfNet)): its voltage cannot be determined."))
        }
        diagnostics += floatingDiagnostics(elements, netlist, nodeOfNet, nodeCount, usersPerNet)

        linearization = Linearization(netlist: netlist, nodeOfNet: nodeOfNet, nodeCount: nodeCount, elements: elements)

        // Telemetry
        var telemetry: [UUID: ComponentTelemetry] = [:]
        var pinInjections: [NodeKey: Double] = [:]
        var totalPower = 0.0
        var componentPowers: [UUID: Double] = [:]
        for i in elements.indices {
            let flat = elements[i].flat
            let model = elements[i].model

            // Current each pin pushes into its net, and the power the part takes from its nets.
            var absorbed = 0.0
            for pin in flat.descriptor.pins {
                let current = elements[i].context.pinCurrent(pin.id)
                pinInjections[.pin(flat.instance.id, pin.id), default: 0] -= current
                absorbed += current * elements[i].context.voltage(pin.id)
            }
            componentPowers[flat.ownerID, default: 0] += absorbed

            // `run` already advanced each part's state once per substep.
            var copy = elements[i].context
            var reading = isDC ? model.telemetry(&elements[i].context) : model.telemetry(&copy)
            if !isDC {
                averages[i].apply(to: &reading)
            }
            for pin in flat.descriptor.pins {
                reading.pinVoltages[pin.id] = elements[i].context.voltage(pin.id)
            }
            if model.isPowerSource { totalPower += max(reading.power, 0) }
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

        var temperatures: [UUID: Double] = [:]
        var failures: [UUID: ComponentFailureState] = [:]
        for element in elements {
            guard let profile = ThermalPhysicsEngine.profile(for: element.context) else {
                continue
            }
            // A DC operating point is what the circuit looks like once it has warmed up.
            let temperature = isDC
                ? ThermalPhysicsEngine.steadyTemperature(
                    power: ThermalPhysicsEngine.stress(for: element.context).power,
                    profile: profile,
                    ambientC: options.ambientTemperatureC
                )
                : element.context.state["tj"] ?? options.ambientTemperatureC
            let state = ThermalPhysicsEngine.failureState(of: element.context, temperatureC: temperature, profile: profile)
            let owner = element.flat.ownerID
            temperatures[owner] = max(temperatures[owner] ?? temperature, temperature)
            failures[owner] = max(failures[owner] ?? state, state)
            if element.model.modelID == "capacitor", let limit = profile.maximumVoltage,
               ThermalPhysicsEngine.stress(for: element.context).voltage > limit {
                diagnostics.append(.make(.warning, "\(element.flat.instance.label) is above its voltage rating.", owner))
            }
            if state == .thermalShutdown && profile.shutdownTemperatureC != nil {
                diagnostics.append(.make(.warning, "\(element.flat.instance.label) has shut down to protect itself from overheating.", owner))
            }
        }

        for (instance, descriptor) in netlist.subcircuitInstances {
            var total = telemetry[instance.id] ?? ComponentTelemetry()
            for pin in descriptor.pins {
                if let net = netlist.net(instance.id, pin.id) { total.pinVoltages[pin.id] = voltage(ofNet: net) }
            }
            telemetry[instance.id] = total
        }

        // Node voltages by world position (top-level pins, junctions and breadboard holes).
        var nodeVoltages: [GridPoint: Double] = [:]
        nodeVoltages.reserveCapacity(prepared.breadboardHoleNets.count + prepared.componentPinNets.count)
        for entry in prepared.breadboardHoleNets {
            nodeVoltages[entry.point] = voltage(ofNet: entry.net)
        }
        for entry in prepared.componentPinNets {
            nodeVoltages[entry.point] = voltage(ofNet: entry.net)
        }

        for label in document.netLabels {
            if let net = netlist.netOfKey[.point(scope: NetlistBuilder.rootScope, label.position)] {
                nodeVoltages[label.position] = voltage(ofNet: net)
            }
        }

        let wireCurrents = wireCurrents(prepared.wireNetwork, pinInjections)
        var wireTelemetry: [UUID: WireTelemetry] = [:]
        wireTelemetry.reserveCapacity(netlist.wires.count)
        for wire in netlist.wires {
            guard let net = netlist.netOfKey[wire.start] else { continue }
            wireTelemetry[wire.id] = WireTelemetry(voltage: voltage(ofNet: net), current: wireCurrents[wire.id] ?? 0)
        }

        lastVoltages = netlist.netOfKey.mapValues { voltage(ofNet: $0) }

        history += probeSamples
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }

        var pinCurrents: [UUID: [String: Double]] = [:]
        for case (.pin(let part, let pin), let current) in pinInjections {
            pinCurrents[part, default: [:]][pin] = current
        }
        var result = SimulationSnapshot(
            time: time,
            nodeVoltages: nodeVoltages,
            componentTelemetry: telemetry,
            wireTelemetry: wireTelemetry,
            oscilloscopeHistory: history,
            diagnostics: diagnostics,
            totalPowerWatts: totalPower,
            isConverged: converged,
            wireCurrents: wireCurrents,
            componentPowers: componentPowers,
            componentTemperaturesC: temperatures,
            componentFailureStates: failures
        )
        result.pinCurrents = pinCurrents
        return result
    }

    // MARK: - Transient

    private struct SolveProblems {
        var failed = false
        var oscillating = false
        /// A part changed state, such as a gate, relay or fuse.
        var switched = false
        /// A waveform is too fast for the substeps one call to `step` is allowed.
        var underResolved = false
        var singular: Set<Int> = []

        mutating func note(_ result: IterationResult) {
            if !result.converged {
                failed = true
            }
            singular.formUnion(result.singular)
        }
    }

    /// Advances the parts by `dt`, rolling a substep back and halving it when it fails to converge,
    /// changes too fast to be accurate, or skips over an event.
    private func run(
        _ elements: inout [Element],
        _ voltages: inout [Double],
        dt: Double,
        problems: inout SolveProblems,
        averages: inout [Averages],
        samples: inout [OscilloscopeSample]
    ) {
        let start = time
        let end = start + dt
        let budget = options.isAdaptive ? max(options.maximumSubsteps, 1) : 1
        let minimum = max(dt / Double(budget), 1e-9)

        // The longest step that resolves the waveforms and resonances present.
        var longest = dt
        var shortestPeriodStep = Double.infinity
        var inductors: [(value: Double, nodes: Set<Int>)] = []
        var capacitors: [(value: Double, nodes: Set<Int>)] = []
        for element in elements {
            if let limit = element.model.maximumStep(element.context) {
                longest = min(longest, limit)
                shortestPeriodStep = min(shortestPeriodStep, limit)
            }
            let nodes = Set(element.context.nodes.values.compactMap { $0 })
            if element.model.modelID == "inductor" {
                inductors.append((element.context.double("inductance", 0.01), nodes))
            } else if element.model.modelID == "capacitor" {
                capacitors.append((element.context.double("capacitance", 1e-4), nodes))
            }
        }
        for inductor in inductors {
            for capacitor in capacitors where !inductor.nodes.isDisjoint(with: capacitor.nodes) {
                longest = min(longest, 2 * .pi * (inductor.value * capacitor.value).squareRoot() / 40)
            }
        }
        longest = options.isAdaptive ? max(longest, minimum) : dt
        // Sources ask for 64 points a period; below about 8 the waveform is no longer the one asked for.
        problems.underResolved = shortestPeriodStep * 8 < longest

        // Sample probes every frame, or every substep when a waveform is much faster than a frame.
        let samplesEverySubstep = longest < dt / 8

        var now = start
        // After a jump nothing is known about how fast the circuit now moves, so the first steps are
        // short and double while they stay accurate. One long step would miss a fast time constant.
        let opening = options.isAdaptive ? max(longest / 64, minimum) : longest
        var h = isDiscontinuous ? opening : longest
        var previousRates = isDiscontinuous ? [:] : lastRates
        var substeps = 0
        var isFrameStart = true

        while end - now > 1e-12 {
            var target = min(now + min(h, longest), end)
            // Do not leave a sliver of a step behind.
            if end - target < min(h, longest) * 1e-3 {
                target = end
            }
            var crossesEdge = false
            // Scripts and latches start in the first solution, so it is kept very short.
            if options.isAdaptive && substeps == 0 && elements.contains(where: { $0.context.isInitialising }) && dt > Self.edgeGuard * 4 {
                target = now + Self.edgeGuard * 2
                crossesEdge = true
            } else if options.isAdaptive && substeps < budget {
                if let edge = nextEvent(elements, after: now + Self.edgeGuard * 1.5), edge < end - 1e-6, edge - Self.edgeGuard <= target {
                    if edge - Self.edgeGuard > now + 1e-12 {
                        target = edge - Self.edgeGuard
                    } else {
                        target = edge + Self.edgeGuard
                        crossesEdge = true
                    }
                } else if let edge = nextEvent(elements, after: now - Self.edgeGuard), edge > now, edge < now + Self.edgeGuard * 1.5 {
                    target = edge + Self.edgeGuard
                    crossesEdge = true
                }
            } else if substeps >= budget {
                target = end
            }
            let step = target - now
            let trapezoidal = options.integration == .trapezoidal && !isDiscontinuous && !crossesEdge

            let saved = elements
            let savedVoltages = voltages
            for i in elements.indices {
                elements[i].context.dt = step
                elements[i].context.time = target
                elements[i].context.isTrapezoidal = trapezoidal
                elements[i].context.isFrameStart = isFrameStart
            }
            let canRefine = options.isAdaptive && !crossesEdge && step > minimum * 2 && substeps < budget
            var attempt = SolveProblems()
            // A substep that can still be halved skips the slow gmin and source stepping.
            let result = settle(&elements, &voltages, &attempt, allowsStepping: !canRefine)
            attempt.note(result)

            var error = 0.0
            var rates: [String: Double] = [:]
            var hasEvent = false
            if options.isAdaptive {
                for i in elements.indices {
                    let element = elements[i]
                    if element.model.localisesEvents && element.context.state["q"] != saved[i].context.state["q"] {
                        hasEvent = true
                    }
                }
            }

            // Telemetry commits each part's state (capacitor voltage, winding current, ...).
            var readings: [ComponentTelemetry] = []
            readings.reserveCapacity(elements.count)
            for i in elements.indices {
                let reading = elements[i].model.telemetry(&elements[i].context)
                for key in elements[i].model.integratedStates(elements[i].context) {
                    let new = elements[i].context.state[key] ?? 0
                    let old = saved[i].context.state[key] ?? 0
                    let name = "\(i).\(key)"
                    rates[name] = (new - old) / step
                    // How far the value landed from where the last slope pointed.
                    if let rate = previousRates[name] {
                        let scale = 0.02 * max(abs(new), key.hasPrefix("v") ? 0.5 : 0.005)
                        error = max(error, abs(new - (old + rate * step)) / scale)
                    }
                }
                readings.append(reading)
            }

            let localise = hasEvent && step > max(minimum, dt / 4_096) * 2
            // Accuracy alone never shrinks a step far below what the waveforms need, unless the value
            // landed wildly elsewhere: something stopped or started conducting part way through.
            let isInaccurate = error > 1 && step > longest / (error > 20 ? 256 : 16)
            if canRefine && (!result.converged || isInaccurate || localise) {
                elements = saved
                voltages = savedVoltages
                h = step / 2
                substeps += 1
                continue
            }

            substeps += 1
            if heat(&elements, dt: step) {
                attempt.switched = true
            }
            problems.failed = problems.failed || attempt.failed
            problems.oscillating = problems.oscillating || attempt.oscillating
            problems.singular.formUnion(attempt.singular)
            now = target
            time = target
            isFrameStart = false
            isDiscontinuous = crossesEdge || hasEvent || attempt.switched
            previousRates = isDiscontinuous ? [:] : rates
            for i in elements.indices {
                states[elements[i].flat.instance.id] = elements[i].context.state
                elements[i].context.isInitialising = false
                averages[i].add(readings[i], weight: step)
            }
            if samplesEverySubstep || end - now <= 1e-12 {
                var values: [UUID: Double] = [:]
                for i in elements.indices where elements[i].model.modelID == "oscilloscope_probe" {
                    values[elements[i].flat.ownerID] = readings[i].voltageDrop
                }
                if !values.isEmpty {
                    samples.append(OscilloscopeSample(time: now, values: values))
                }
            }
            if !crossesEdge && error < 0.25 {
                h = min(max(h, step) * 2, longest)
            } else if crossesEdge {
                h = opening
            }
            if hasEvent || attempt.switched {
                h = opening
            }
        }
        time = end
        lastRates = previousRates
    }

    /// Advances every part's temperature over an accepted substep.
    ///
    /// Returns `true` if a part shut down or restarted, which changes the circuit for the next substep.
    private func heat(_ elements: inout [Element], dt: Double) -> Bool {
        var switched = false
        let ambient = options.ambientTemperatureC
        for i in elements.indices {
            guard let profile = ThermalPhysicsEngine.profile(for: elements[i].context) else {
                continue
            }
            let temperature = ThermalPhysicsEngine.advance(
                temperatureC: elements[i].context.state["tj"] ?? ambient,
                power: ThermalPhysicsEngine.stress(for: elements[i].context).power,
                dt: dt,
                profile: profile,
                ambientC: ambient
            )
            elements[i].context.state["tj"] = temperature
            guard profile.shutdownTemperatureC != nil else {
                continue
            }
            let was = elements[i].context.state["tsd"] == 1
            let isShutDown = ThermalPhysicsEngine.isShutDown(temperatureC: temperature, wasShutDown: was, profile: profile)
            elements[i].context.state["tsd"] = isShutDown ? 1 : 0
            switched = switched || isShutDown != was
        }
        return switched
    }

    private func nextEvent(_ elements: [Element], after time: Double) -> Double? {
        elements.compactMap { $0.model.nextEvent($0.context, after: time) }.min()
    }

    // MARK: - Events

    /// Solves the circuit, then runs delta cycles until no part wants to change state.
    ///
    /// Parts with a propagation delay only schedule their change: the earliest changes are applied,
    /// the circuit is solved again and the rest are re-evaluated against the new voltages.
    private func settle(
        _ elements: inout [Element],
        _ voltages: inout [Double],
        _ problems: inout SolveProblems,
        allowsStepping: Bool = true
    ) -> IterationResult {
        var result = solveNonlinear(&elements, &voltages, allowsStepping: allowsStepping)
        for cycle in 0..<Self.maxDeltaCycles {
            var changed = false
            var pending: [(index: Int, delay: Double, state: ComponentState)] = []
            for i in elements.indices {
                if let delay = elements[i].model.propagationDelay {
                    let old = elements[i].context.state
                    if elements[i].model.postSolve(&elements[i].context) {
                        pending.append((i, delay, elements[i].context.state))
                        elements[i].context.state = old
                    }
                } else if elements[i].model.postSolve(&elements[i].context) {
                    changed = true
                }
            }
            if InfraredLink.couple(&elements) {
                changed = true
            }
            if let earliest = pending.map(\.delay).min() {
                for event in pending where event.delay == earliest {
                    elements[event.index].context.state = event.state
                    changed = true
                    // A loop that will not settle is broken by moving one part at a time.
                    if cycle > 16 {
                        break
                    }
                }
            }
            if !changed {
                return result
            }
            problems.switched = true
            result = solveNonlinear(&elements, &voltages, allowsStepping: allowsStepping)
        }
        problems.oscillating = true
        return result
    }

    // MARK: - Newton

    /// Newton-Raphson, falling back to gmin stepping and then source stepping.
    private func solveNonlinear(_ elements: inout [Element], _ voltages: inout [Double], allowsStepping: Bool) -> IterationResult {
        let start = voltages
        let states = elements.map(\.context.state)
        let direct = iterate(&elements, &voltages)
        if direct.converged || !allowsStepping {
            return direct
        }

        func restart() {
            voltages = start
            for i in elements.indices {
                elements[i].context.state = states[i]
            }
        }

        restart()
        var shunt = 1e-2
        var result = direct
        while shunt > 1e-12 {
            result = iterate(&elements, &voltages, shunt: shunt)
            if !result.converged {
                break
            }
            shunt /= 10
        }
        if result.converged {
            result = iterate(&elements, &voltages)
            if result.converged {
                return result
            }
        }

        restart()
        voltages = [Double](repeating: 0, count: voltages.count)
        for level in 1...20 {
            result = iterate(&elements, &voltages, sourceScale: Double(level) / 20)
            if !result.converged {
                break
            }
        }
        if !result.converged {
            restart()
            result = iterate(&elements, &voltages)
        }
        return result
    }

    private func prepareSolverBuffers(size n: Int) {
        let matrixCount = n * n
        if matrixBuffer.count != matrixCount {
            matrixBuffer = [Double](repeating: 0, count: matrixCount)
        } else if matrixCount > 0 {
            matrixBuffer.withUnsafeMutableBufferPointer { buf in
                buf.initialize(repeating: 0)
            }
        }
        if rhsBuffer.count != n {
            rhsBuffer = [Double](repeating: 0, count: n)
        } else if n > 0 {
            rhsBuffer.withUnsafeMutableBufferPointer { buf in
                buf.initialize(repeating: 0)
            }
        }
        if solutionBuffer.count != n {
            solutionBuffer = [Double](repeating: 0, count: n)
        }
        islandsBuffer.reset(count: n + 1)
    }

    private func iterate(
        _ elements: inout [Element],
        _ voltages: inout [Double],
        shunt: Double = 0,
        sourceScale: Double = 1
    ) -> IterationResult {
        let n = voltages.count
        var isSettled = false
        var isNearlySettled = false
        var singular: [Int] = []
        for _ in 0..<Self.maxIterations {
            prepareSolverBuffers(size: n)
            var needsIteration = false

            for i in elements.indices {
                elements[i].context.voltages = voltages
                elements[i].context.sourceScale = sourceScale
                elements[i].context.stamps.removeAll(keepingCapacity: true)
                elements[i].context.needsIteration = false
                elements[i].model.stamp(&elements[i].context)
                needsIteration = needsIteration || elements[i].context.needsIteration

                for entry in elements[i].context.stamps {
                    Self.assemble(entry.stamp, &matrixBuffer, &rhsBuffer, &islandsBuffer, size: n)
                }
            }

            // Tie each floating island to 0 V at one node; no current can flow through a single tie.
            for node in 0..<n {
                let diag = node * n + node
                matrixBuffer[diag] += Self.gmin + shunt
                if islandsBuffer.find(node) != islandsBuffer.find(n) {
                    matrixBuffer[diag] += 1e-3
                    islandsBuffer.union(node, n)
                }
            }

            // The stamps are exact at `voltages`, so `A v - b` is the current Kirchhoff says is missing.
            // Nodes held only by leakage jitter by rounding error alone, so a current balance that is
            // exact to a picoamp is accepted while the voltage is still moving by a millivolt or less.
            if (isSettled || (isNearlySettled && Self.residualIsSmall(matrixBuffer, rhsBuffer, voltages, size: n, absolute: 1e-12, relative: 0)))
                && !needsIteration && Self.residualIsSmall(matrixBuffer, rhsBuffer, voltages, size: n) {
                return IterationResult(converged: true, singular: singular)
            }

            // Solve directly in-place on the flat matrix and rhs buffers (zero per-iteration copy).
            LinearSolver.solve(&matrixBuffer, &rhsBuffer, size: n, into: &solutionBuffer, singular: &singularBuffer)
            singular = singularBuffer
            isSettled = true
            isNearlySettled = true
            for i in 0..<n {
                let delta = abs(solutionBuffer[i] - voltages[i])
                if delta > 1e-3 {
                    isNearlySettled = false
                }
                if delta > 1e-6 + 1e-6 * abs(solutionBuffer[i]) {
                    isSettled = false
                }
                voltages[i] = solutionBuffer[i]
            }
            for i in elements.indices {
                elements[i].context.voltages = voltages
            }
        }
        return IterationResult(converged: false, singular: singular)
    }

    private static func assemble(_ stamp: Stamp, _ a: inout [Double], _ b: inout [Double], _ islands: inout UnionFind, size n: Int) {
        switch stamp {
        case let .conductance(p, q, g):
            if let p {
                a[p * n + p] += g
            }
            if let q {
                a[q * n + q] += g
            }
            if let p, let q {
                a[p * n + q] -= g
                a[q * n + p] -= g
            }
            if g > 0 {
                islands.union(p ?? n, q ?? n)
            }
        case let .current(p, q, amps):
            if let p {
                b[p] -= amps
            }
            if let q {
                b[q] += amps
            }
        case let .transconductance(p, q, cp, cn, gm):
            if let p {
                let rowBase = p * n
                if let cp { a[rowBase + cp] += gm }
                if let cn { a[rowBase + cn] -= gm }
            }
            if let q {
                let rowBase = q * n
                if let cp { a[rowBase + cp] -= gm }
                if let cn { a[rowBase + cn] += gm }
            }
            // A controlled source that senses its own output, or is referenced to ground, drives its node.
            if let q, cp == q, gm != 0 {
                islands.union(q, p ?? n)
            } else if p == nil && gm != 0 {
                islands.union(q ?? n, n)
            }
        }
    }

    private static func residualIsSmall(
        _ a: [Double],
        _ b: [Double],
        _ v: [Double],
        size n: Int,
        absolute: Double = 1e-9,
        relative: Double = 1e-6
    ) -> Bool {
        guard n > 0 else { return true }
        return a.withUnsafeBufferPointer { aBuf in
            b.withUnsafeBufferPointer { bBuf in
                v.withUnsafeBufferPointer { vBuf in
                    let ap = aBuf.baseAddress!
                    let bp = bBuf.baseAddress!
                    let vp = vBuf.baseAddress!
                    for row in 0..<n {
                        let rowBase = row * n
                        var sum = -bp[row]
                        var scale = abs(bp[row])
                        for column in 0..<n {
                            let aij = ap[rowBase + column]
                            if aij != 0 {
                                let term = aij * vp[column]
                                sum += term
                                scale += abs(term)
                            }
                        }
                        if !(abs(sum) <= absolute + relative * scale) {
                            return false
                        }
                    }
                    return true
                }
            }
        }
    }

    // MARK: - Diagnostics

    private func name(ofNode node: Int, _ netlist: Netlist, _ nodeOfNet: [Int?]) -> String {
        var pins: [String] = []
        for flat in netlist.components {
            for pin in flat.descriptor.pins {
                if let net = netlist.net(flat.instance.id, pin.id), nodeOfNet[net] == node {
                    pins.append("\(flat.instance.label).\(pin.label)")
                }
            }
        }
        return pins.isEmpty ? "node \(node + 1)" : "node " + pins.sorted().prefix(4).joined(separator: ", ")
    }

    /// Nodes wired together with no DC path to ground, whose voltage is therefore arbitrary.
    private func floatingDiagnostics(
        _ elements: [Element],
        _ netlist: Netlist,
        _ nodeOfNet: [Int?],
        _ n: Int,
        _ usersPerNet: [Int]
    ) -> [SimulationDiagnostic] {
        if rhsBuffer.count != n {
            rhsBuffer = [Double](repeating: 0, count: n)
        } else if n > 0 {
            rhsBuffer.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        }
        islandsBuffer.reset(count: n + 1)
        for element in elements {
            for entry in element.context.stamps {
                switch entry.stamp {
                case let .conductance(p, q, g):
                    if g > 0 {
                        islandsBuffer.union(p ?? n, q ?? n)
                    }
                case let .current(p, q, amps):
                    if let p { rhsBuffer[p] -= amps }
                    if let q { rhsBuffer[q] += amps }
                case let .transconductance(p, q, cp, _, gm):
                    if let q, cp == q, gm != 0 {
                        islandsBuffer.union(q, p ?? n)
                    } else if p == nil && gm != 0 {
                        islandsBuffer.union(q ?? n, n)
                    }
                }
            }
        }
        var wired: Set<Int> = []
        for (net, node) in nodeOfNet.enumerated() {
            if let node, usersPerNet[net] > 1 {
                wired.insert(node)
            }
        }
        var groups: [Int: [Int]] = [:]
        for node in 0..<n where islandsBuffer.find(node) != islandsBuffer.find(n) && wired.contains(node) {
            groups[islandsBuffer.find(node), default: []].append(node)
        }
        return groups.values.sorted { $0[0] < $1[0] }.map { nodes in
            let forced = abs(nodes.reduce(0) { $0 + rhsBuffer[$1] }) > 1e-9
            let label = name(ofNode: nodes[0], netlist, nodeOfNet)
            return .make(
                forced ? .warning : .info,
                "Floating \(label): no DC path to ground, so it is held at 0 V for reference."
            )
        }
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

    /// Works out, once per topology, which points each net's copper joins and how its wires connect them.
    ///
    /// Copper (strips, overlaps, net labels, internal links) has no resistance, so points it joins are
    /// one node and a wire across them carries nothing. Each wire is then an equal small resistance,
    /// which shares the current between parallel wires and around loops.
    private func buildWireNetwork(_ netlist: Netlist) -> WireNetwork {
        var index: [NodeKey: Int] = [:]
        var copper = UnionFind()

        func id(_ key: NodeKey) -> Int {
            if let i = index[key] {
                return i
            }
            let i = copper.makeSet()
            index[key] = i
            return i
        }
        for (a, b) in netlist.links {
            copper.union(id(a), id(b))
        }
        var neighbours: [Int: [Int]] = [:]
        var ends: [(id: UUID, start: Int, end: Int)] = []
        for wire in netlist.wires {
            let first = id(wire.start)
            let second = id(wire.end)
            let start = copper.find(first)
            let end = copper.find(second)
            ends.append((wire.id, start, end))
            if start != end {
                neighbours[start, default: []].append(end)
                neighbours[end, default: []].append(start)
            }
        }

        var groups: [WireNetwork.Group] = []
        var visited: Set<Int> = []
        let ground = index[.ground].map { copper.find($0) }
        // Ground is the first reference, so any return current drains there.
        let roots = (ground.map { [$0] } ?? []) + neighbours.keys.sorted()
        for root in roots where !visited.contains(root) {
            var members = [root]
            visited.insert(root)
            var head = 0
            while head < members.count {
                for next in neighbours[members[head]] ?? [] where !visited.contains(next) {
                    visited.insert(next)
                    members.append(next)
                }
                head += 1
            }
            // The first node is the 0 V reference; the others are unknowns in the Laplacian.
            let unknowns = Array(members.dropFirst())
            guard !unknowns.isEmpty else {
                continue
            }
            let position = Dictionary(uniqueKeysWithValues: unknowns.enumerated().map { ($0.element, $0.offset) })
            let size = unknowns.count
            var matrix = [Double](repeating: 0, count: size * size)
            for (row, node) in unknowns.enumerated() {
                for next in neighbours[node] ?? [] {
                    matrix[row * size + row] += 1
                    if let column = position[next] {
                        matrix[row * size + column] -= 1
                    }
                }
            }
            groups.append(WireNetwork.Group(unknowns: unknowns, matrix: matrix))
        }

        let nodeOfKey = index.mapValues { copper.find($0) }
        return WireNetwork(nodeOfKey: nodeOfKey, groups: groups, ends: ends)
    }

    /// Wire currents from Kirchhoff's current law on each net.
    private func wireCurrents(_ network: WireNetwork, _ injections: [NodeKey: Double]) -> [UUID: Double] {
        guard !network.ends.isEmpty else {
            return [:]
        }
        var injected: [Int: Double] = [:]
        for (key, amps) in injections {
            if let node = network.nodeOfKey[key] {
                injected[node, default: 0] += amps
            }
        }

        var potential: [Int: Double] = [:]
        for group in network.groups {
            var matrix = group.matrix
            var rhs = group.unknowns.map { injected[$0] ?? 0 }
            let solution = LinearSolver.solve(&matrix, &rhs, size: group.unknowns.count).values
            for (row, node) in group.unknowns.enumerated() {
                potential[node] = solution[row]
            }
        }

        var result: [UUID: Double] = [:]
        for wire in network.ends {
            result[wire.id] = wire.start == wire.end ? 0 : (potential[wire.start] ?? 0) - (potential[wire.end] ?? 0)
        }
        return result
    }
}
