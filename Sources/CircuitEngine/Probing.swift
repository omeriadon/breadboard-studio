import CircuitCore
import Foundation

// MARK: - Quantities

/// A spot on the circuit whose voltage can be read.
public enum ProbeNode: Hashable, Codable, Sendable {
    case endpoint(PinEndpoint)
    case wire(UUID)

    /// Volts against ground, or `nil` when the spot no longer exists or has not been solved.
    public func voltage(in snapshot: SimulationSnapshot, document: CircuitDocument) -> Double? {
        switch self {
        case .wire(let id):
            return snapshot.wireTelemetry[id]?.voltage
        case .endpoint(let endpoint):
            if case .componentPin(let componentID, let pinID) = endpoint,
               let volts = snapshot.componentTelemetry[componentID]?.pinVoltages[pinID] {
                return volts
            }
            if let point = document.worldPosition(for: endpoint), let volts = snapshot.nodeVoltages[point] {
                return volts
            }
            // Bare junctions are only reported through the wires that end on them.
            let wire = document.wires.first { $0.start == endpoint || $0.end == endpoint }
            return wire.flatMap { snapshot.wireTelemetry[$0.id]?.voltage }
        }
    }

    /// Short schematic-style name, such as `R1.1`.
    public func name(in document: CircuitDocument) -> String {
        switch self {
        case .wire(let id):
            guard let wire = document.wires.first(where: { $0.id == id }) else { return "?" }
            if case .gridJunction = wire.start, case .componentPin = wire.end {
                return ProbeNode.endpoint(wire.end).name(in: document)
            }
            return ProbeNode.endpoint(wire.start).name(in: document)
        case .endpoint(.componentPin(let componentID, let pinID)):
            guard let component = document.component(id: componentID) else { return "?" }
            let pin = document.descriptor(for: component.typeID)?.pins.first { $0.id == pinID }?.label ?? pinID
            return "\(component.label).\(pin)"
        case .endpoint(.breadboardHole(let breadboardID, let holeID)):
            guard let board = document.breadboard(id: breadboardID) else { return "?" }
            let hole = board.spec.holes.first { $0.id == holeID }?.displayLabel ?? holeID
            return "\(board.label).\(hole)"
        case .endpoint(.gridJunction(let point)):
            return "\(point.x),\(point.y)"
        }
    }
}

/// What a scope channel plots.
public enum ProbeQuantity: Hashable, Codable, Sendable {
    case voltage(ProbeNode)
    /// `V(plus) - V(minus)`.
    case differential(plus: ProbeNode, minus: ProbeNode)
    case current(componentID: UUID)
    /// Instantaneous `V × I` absorbed by the part; negative while it delivers power.
    case power(componentID: UUID)

    public var unit: String {
        switch self {
        case .voltage, .differential: return "V"
        case .current: return "A"
        case .power: return "W"
        }
    }

    public func value(in snapshot: SimulationSnapshot, document: CircuitDocument) -> Double? {
        switch self {
        case .voltage(let node):
            return node.voltage(in: snapshot, document: document)
        case .differential(let plus, let minus):
            guard let a = plus.voltage(in: snapshot, document: document),
                  let b = minus.voltage(in: snapshot, document: document) else { return nil }
            return a - b
        case .current(let id):
            return snapshot.componentTelemetry[id]?.current
        case .power(let id):
            return snapshot.componentPowers[id] ?? snapshot.componentTelemetry[id]?.power
        }
    }

    public func title(in document: CircuitDocument) -> String {
        func part(_ id: UUID) -> String { document.component(id: id)?.label ?? "?" }
        switch self {
        case .voltage(let node):
            return "V(\(node.name(in: document)))"
        case .differential(let plus, let minus):
            return "V(\(plus.name(in: document)))-V(\(minus.name(in: document)))"
        case .current(let id):
            return "I(\(part(id)))"
        case .power(let id):
            return "P(\(part(id)))"
        }
    }
}

// MARK: - Recording

public struct ProbeSample: Hashable, Sendable {
    public var time: Double
    public var value: Double

    public init(time: Double, value: Double) {
        self.time = time
        self.value = value
    }
}

/// The last few solver snapshots, so a trace exists as soon as something is probed or hovered.
public struct SnapshotRing: Sendable {
    public private(set) var snapshots: [SimulationSnapshot] = []
    public let capacity: Int

    public init(capacity: Int = 120) {
        self.capacity = capacity
    }

    public mutating func append(_ snapshot: SimulationSnapshot) {
        var copy = snapshot
        copy.oscilloscopeHistory = []
        copy.diagnostics = []
        if let last = snapshots.last {
            if copy.time < last.time {
                snapshots.removeAll()
            } else if copy.time == last.time {
                snapshots.removeLast()
            }
        }
        snapshots.append(copy)
        if snapshots.count > capacity {
            snapshots.removeFirst(snapshots.count - capacity)
        }
    }

    public mutating func clear() {
        snapshots.removeAll()
    }

    public func samples(of quantity: ProbeQuantity, document: CircuitDocument) -> [ProbeSample] {
        snapshots.compactMap { snapshot in
            quantity.value(in: snapshot, document: document).map { ProbeSample(time: snapshot.time, value: $0) }
        }
    }
}

/// One directly probed trace on the scope.
public struct ProbeChannel: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var quantity: ProbeQuantity
    public var colorName: String
    public var samples: [ProbeSample]

    public init(id: UUID = UUID(), quantity: ProbeQuantity, colorName: String, samples: [ProbeSample] = []) {
        self.id = id
        self.quantity = quantity
        self.colorName = colorName
        self.samples = samples
    }
}

public struct ProbeRecorder: Sendable {
    public static let colorNames = ["Blue", "Yellow", "Green", "Red", "Cyan"]

    public private(set) var channels: [ProbeChannel] = []
    private var ring = SnapshotRing(capacity: 240)
    public var depth: Int

    public init(depth: Int = 600) {
        self.depth = depth
    }

    /// Adds a trace, or returns the existing one for the same quantity.
    @discardableResult
    public mutating func add(_ quantity: ProbeQuantity, document: CircuitDocument) -> UUID {
        if let existing = channels.first(where: { $0.quantity == quantity }) { return existing.id }
        let used = channels.map(\.colorName)
        let color = Self.colorNames.first { !used.contains($0) } ?? Self.colorNames[channels.count % Self.colorNames.count]
        let channel = ProbeChannel(quantity: quantity, colorName: color, samples: ring.samples(of: quantity, document: document))
        channels.append(channel)
        return channel.id
    }

    public mutating func remove(id: UUID) {
        channels.removeAll { $0.id == id }
    }

    public mutating func record(_ snapshot: SimulationSnapshot, document: CircuitDocument) {
        ring.append(snapshot)
        for index in channels.indices {
            guard let value = channels[index].quantity.value(in: snapshot, document: document) else { continue }
            if channels[index].samples.last?.time == snapshot.time {
                channels[index].samples.removeLast()
            }
            channels[index].samples.append(ProbeSample(time: snapshot.time, value: value))
            if channels[index].samples.count > depth {
                channels[index].samples.removeFirst(channels[index].samples.count - depth)
            }
        }
    }

    /// Drops the recorded traces but keeps what is being probed.
    public mutating func clearSamples() {
        ring.clear()
        for index in channels.indices { channels[index].samples = [] }
    }

    public mutating func removeAll() {
        ring.clear()
        channels = []
    }
}

// MARK: - Thermal / Overload

public struct ComponentOverload: Equatable, Sendable {
    public var value: Double
    public var limit: Double
    /// Empty when the part's own model flagged it and no numeric limit applies.
    public var unit: String

    public var ratio: Double { limit > 0 ? value / limit : 1 }

    public var message: String {
        guard !unit.isEmpty else { return "Overload: rating exceeded" }
        if unit == "A" {
            return String(format: "Overload: %.0f mA > %.0f mA", value * 1000, limit * 1000)
        }
        return String(format: "Overload: %.2f W > %.2f W", value, limit)
    }
}

public enum OverloadDetector {
    public static let resistorRating = 0.25
    public static let ledCurrentLimit = 0.030
    public static let semiconductorPowerLimit = 0.5

    /// Semiconductors and ICs, whose packages share one dissipation limit. Modules and boards are
    /// left to their own models.
    private static let powerLimited: Set<SymbolKind> = [
        .diode, .zenerDiode, .npnTransistor, .pnpTransistor, .nMosfet, .pMosfet, .opAmp, .timer555, .customIC,
        .lm7805, .ams1117, .l293d, .pc817, .levelShifter, .cd4511, .cd4017,
        .ic74HC00, .ic74HC02, .ic74HC04, .ic74HC08, .ic74HC14, .ic74HC32, .ic74HC74, .ic74HC86,
        .ic74HC138, .ic74HC161, .ic74HC595,
    ]

    public static func overload(
        for component: ComponentInstance,
        symbolKind: SymbolKind,
        telemetry: ComponentTelemetry?,
        power: Double?
    ) -> ComponentOverload? {
        guard let telemetry else { return nil }
        let watts = power ?? telemetry.power
        switch symbolKind {
        case .resistor:
            let rating = component.doubleProperty("powerRating", default: resistorRating)
            if watts > rating { return ComponentOverload(value: watts, limit: rating, unit: "W") }
        case .led:
            let limit = component.doubleProperty("maxCurrent", default: ledCurrentLimit)
            if abs(telemetry.current) > limit {
                return ComponentOverload(value: abs(telemetry.current), limit: limit, unit: "A")
            }
        case let kind where powerLimited.contains(kind):
            if watts > semiconductorPowerLimit {
                return ComponentOverload(value: watts, limit: semiconductorPowerLimit, unit: "W")
            }
        default:
            break
        }
        if telemetry.isOvercurrent || telemetry.isBlown {
            return ComponentOverload(value: 1.5, limit: 1, unit: "")
        }
        return nil
    }
}
