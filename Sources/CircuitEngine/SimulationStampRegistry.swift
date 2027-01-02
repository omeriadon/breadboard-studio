import Foundation
import CircuitCore

/// Persistent per-component values that survive between simulation steps
/// (capacitor voltage, latch state, Newton warm start, ...).
public typealias ComponentState = [String: Double]

/// A linearised element contributed to the MNA system. Node `nil` is the ground reference.
enum Stamp {
    case conductance(a: Int?, b: Int?, g: Double)
    /// Fixed current flowing from `a` through the element to `b`.
    case current(a: Int?, b: Int?, amps: Double)
    /// Current `gm * (v(cp) - v(cn))` flowing from `a` through the element to `b`.
    case transconductance(a: Int?, b: Int?, cp: Int?, cn: Int?, gm: Double)
}

/// A stamp plus the pins it flows between (`nil` is the ground reference).
struct StampEntry {
    var stamp: Stamp
    var from: String?
    var to: String?
}

/// Everything a simulation model needs to stamp itself and report readings.
/// Unknown pin IDs read as 0 V and are ignored when stamped.
public struct StampContext {
    public let component: ComponentInstance
    public let descriptor: ComponentDescriptor
    /// Time step in seconds. Meaningless when `isDC` is true.
    public internal(set) var dt: Double
    public internal(set) var time: Double
    /// `true` while solving the DC operating point (capacitors open, inductors shorted).
    public let isDC: Bool
    public var state: ComponentState
    /// `true` when this step integrates with the trapezoidal rule.
    public internal(set) var isTrapezoidal = false
    /// `true` for the first substep of a call to `CircuitSimulator.step`.
    public internal(set) var isFrameStart = true
    /// `true` on the very first solution, while logic outputs are still settling.
    public internal(set) var isInitialising = false
    /// Scales every independent source, for source stepping.
    var sourceScale = 1.0

    let nodes: [String: Int?]
    let wiredPins: Set<String>
    var voltages: [Double] = []
    var stamps: [StampEntry] = []
    var needsIteration = false

    // MARK: Properties (instance value, else catalog default)

    public func property(_ key: String) -> PropertyValue? {
        component.properties[key] ?? descriptor.properties.first { $0.key == key }?.defaultValue
    }

    public func double(_ key: String, _ fallback: Double) -> Double { property(key)?.doubleValue ?? fallback }
    public func bool(_ key: String, _ fallback: Bool) -> Bool { property(key)?.boolValue ?? fallback }
    public func string(_ key: String, _ fallback: String) -> String { property(key)?.stringValue ?? fallback }

    // MARK: Readings

    /// `true` if the pin shares its net with anything besides itself.
    public func isConnected(_ pin: String) -> Bool { wiredPins.contains(pin) }

    public func voltage(_ pin: String) -> Double {
        guard let node = nodes[pin] ?? nil, node < voltages.count else { return 0 }
        return voltages[node]
    }

    public func voltage(_ a: String, _ b: String) -> Double { voltage(a) - voltage(b) }

    /// Current flowing from the circuit into `pin`, evaluated from this component's stamps.
    public func pinCurrent(_ pin: String) -> Double {
        func v(_ n: Int?) -> Double { n.map { $0 < voltages.count ? voltages[$0] : 0 } ?? 0 }
        var total = 0.0
        for entry in stamps where entry.from == pin || entry.to == pin {
            let flow: Double
            switch entry.stamp {
            case let .conductance(a, b, g): flow = g * (v(a) - v(b))
            case let .current(_, _, amps): flow = amps
            case let .transconductance(_, _, cp, cn, gm): flow = gm * (v(cp) - v(cn))
            }
            if entry.from == pin { total += flow }
            if entry.to == pin { total -= flow }
        }
        return total
    }

    // MARK: Stamping

    public mutating func conductance(_ a: String, _ b: String, _ g: Double) {
        guard let na = nodes[a], let nb = nodes[b] else { return }
        add(.conductance(a: na, b: nb, g: g), a, b)
    }

    public mutating func resistor(_ a: String, _ b: String, _ ohms: Double) {
        conductance(a, b, 1 / max(ohms, 1e-6))
    }

    /// Fixed current flowing from `a` through the component to `b`.
    public mutating func current(from a: String, to b: String, _ amps: Double) {
        guard let na = nodes[a], let nb = nodes[b] else { return }
        add(.current(a: na, b: nb, amps: amps), a, b)
    }

    public mutating func transconductance(from a: String, to b: String, control cp: String, _ cn: String, _ gm: Double) {
        guard let na = nodes[a], let nb = nodes[b], let ncp = nodes[cp], let ncn = nodes[cn] else { return }
        add(.transconductance(a: na, b: nb, cp: ncp, cn: ncn, gm: gm), a, b)
    }

    /// Voltage source with series resistance (Norton equivalent).
    public mutating func source(_ positive: String, _ negative: String, volts: Double, ohms: Double) {
        let g = 1 / max(ohms, 1e-4)
        conductance(positive, negative, g)
        current(from: negative, to: positive, g * volts * sourceScale)
    }

    /// Voltage source with series resistance from the ground reference to `pin`.
    public mutating func sourceToReference(_ pin: String, volts: Double, ohms: Double) {
        guard let node = nodes[pin] else { return }
        let g = 1 / max(ohms, 1e-4)
        add(.conductance(a: node, b: nil, g: g), pin, nil)
        add(.current(a: nil, b: node, amps: g * volts * sourceScale), nil, pin)
    }

    /// A fixed current driven into `pin` out of the `rail` pin, as a current-limited output does.
    mutating func currentStage(_ pin: String, rail: String, amps: Double) {
        guard let out = nodes[pin] else {
            return
        }
        let supplyPin = isConnected(rail) ? rail : nil
        add(.current(a: supplyPin.flatMap { nodes[$0] ?? nil }, b: out, amps: amps * sourceScale), supplyPin, pin)
    }

    /// An output stage that draws its current from the `rail` pin, so the supply sees the load.
    ///
    /// The current from `rail` into `pin` is `g * (volts + Σ gain * (v(plus) - v(minus)) - v(pin))`.
    /// An unconnected or missing `rail`, and any `nil` term pin, mean the ground reference.
    ///
    /// Given `sinksInto`, current the stage sinks leaves through that pin instead of flowing back
    /// into `rail`, where it would lift the supply above what feeds it.
    mutating func outputStage(
        _ pin: String,
        rail: String?,
        sinksInto returnPin: String? = nil,
        volts: Double = 0,
        terms: [(plus: String, minus: String?, gain: Double)] = [],
        ohms: Double
    ) {
        guard let out = nodes[pin] else {
            return
        }
        var path = rail
        if let returnPin {
            var target = volts * sourceScale
            for term in terms {
                target += term.gain * (voltage(term.plus) - (term.minus.map { voltage($0) } ?? 0))
            }
            if isSinking(pin, current: target - voltage(pin)) { path = returnPin }
        }
        let supplyPin = path.flatMap { isConnected($0) ? $0 : nil }
        let supply: Int? = supplyPin.flatMap { nodes[$0] ?? nil }
        let g = 1 / max(ohms, 1e-4)
        add(.transconductance(a: supply, b: out, cp: out, cn: nil, gm: -g), supplyPin, pin)
        for term in terms {
            guard let plus = nodes[term.plus] else {
                continue
            }
            let minus: Int? = term.minus.flatMap { nodes[$0] ?? nil }
            add(.transconductance(a: supply, b: out, cp: plus, cn: minus, gm: g * term.gain), supplyPin, pin)
        }
        add(.current(a: supply, b: out, amps: g * volts * sourceScale), supplyPin, pin)
    }

    /// Which way `pin` is carrying current, remembered so a near-zero reading does not flip it.
    mutating func isSinking(_ pin: String, current: Double) -> Bool {
        let key = "sink:\(pin)"
        let was = state[key] == 1
        let isSinking = current < -1e-6 ? true : current > 1e-6 ? false : was
        if isSinking != was {
            state[key] = isSinking ? 1 : 0
            requireIteration()
        }
        return isSinking
    }

    mutating func add(_ stamp: Stamp, _ from: String?, _ to: String?) {
        stamps.append(StampEntry(stamp: stamp, from: from, to: to))
    }

    /// Ask the solver for another Newton iteration (a region changed or a step was limited).
    public mutating func requireIteration() { needsIteration = true }
}

/// Custom MNA behaviour for a family of components, keyed by `ComponentDescriptor.simulationModelID`.
public protocol ComponentSimulationModel: Sendable {
    var modelID: String { get }
    /// Called on every Newton iteration.
    func stamp(_ context: inout StampContext)
    /// Called after convergence. Return `true` to solve this step again (e.g. a fuse just blew).
    func postSolve(_ context: inout StampContext) -> Bool
    /// Called once per step with the final solution. May update `context.state`.
    func telemetry(_ context: inout StampContext) -> ComponentTelemetry
    /// Mistakes in the part's own configuration, such as an unreadable script.
    func problems(_ context: StampContext) -> [String]
    /// Pins that are shorted together inside the part.
    func internalPinGroups(_ descriptor: ComponentDescriptor) -> [[String]]
    /// Pin used as node 0 when the circuit has no ground symbol.
    func referencePinID(_ descriptor: ComponentDescriptor) -> String?
    /// `true` if `ComponentTelemetry.power` is delivered to the circuit.
    var isPowerSource: Bool { get }
    /// Delay between an input change and the outputs following it. A part with a delay changes
    /// its state in `postSolve` through the event queue; `nil` applies changes at once.
    var propagationDelay: Double? { get }
    /// `true` if the simulator should narrow the time step around this part's state changes,
    /// because an analog voltage decides when they happen.
    var localisesEvents: Bool { get }
    /// The next time after `time` at which this part's output jumps.
    func nextEvent(_ context: StampContext, after time: Double) -> Double?
    /// The longest time step that still resolves this part's own waveform.
    func maximumStep(_ context: StampContext) -> Double?
    /// State keys holding integrated quantities (capacitor voltage, winding current).
    func integratedStates(_ context: StampContext) -> [String]
}

public extension ComponentSimulationModel {
    func postSolve(_ context: inout StampContext) -> Bool { false }
    func problems(_ context: StampContext) -> [String] { [] }
    func internalPinGroups(_ descriptor: ComponentDescriptor) -> [[String]] { [] }
    func referencePinID(_ descriptor: ComponentDescriptor) -> String? { nil }
    var isPowerSource: Bool { false }
    var propagationDelay: Double? { nil }
    var localisesEvents: Bool { false }
    func nextEvent(_ context: StampContext, after time: Double) -> Double? { nil }
    func maximumStep(_ context: StampContext) -> Double? { nil }
    func integratedStates(_ context: StampContext) -> [String] { [] }
}

/// Thread-safe registry of simulation models. Register new ones to extend the solver.
public final class SimulationStampRegistry: @unchecked Sendable {
    public static let shared = SimulationStampRegistry()

    private let lock = NSLock()
    private var models: [String: ComponentSimulationModel] = [:]

    public init(includeBuiltIns: Bool = true) {
        if includeBuiltIns {
            BuiltInSimulationModels.all.forEach(register)
            ExpansionSimulationModels.all.forEach(register)
            MegaSimulationModels.all.forEach(register)
            DigitalLogicSimulationModels.all.forEach(register)
            AnalogCommSimulationModels.all.forEach(register)
            PowerInterfaceSimulationModels.all.forEach(register)
            ProElectronicsSimulationModels.all.forEach(register)
            ProMakerSimulationModels.all.forEach(register)
            SPICESourceModels.all.forEach(register)
        }
    }

    public func register(_ model: ComponentSimulationModel) {
        lock.lock()
        defer { lock.unlock() }
        models[model.modelID] = model
    }

    public func model(for modelID: String) -> ComponentSimulationModel? {
        lock.lock()
        defer { lock.unlock() }
        return models[modelID]
    }
}
