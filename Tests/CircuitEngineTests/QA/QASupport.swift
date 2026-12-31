import Foundation
import Testing
import CircuitCore
import CircuitEngine

/// Builds a free-form circuit for the QA suites. Parts are spaced far apart so that
/// only explicit wires connect them.
struct QABench {
    private(set) var document = CircuitDocument()
    private var ids: [String: UUID] = [:]

    @discardableResult
    mutating func add(_ typeID: String, _ label: String, _ properties: [String: PropertyValue] = [:]) -> UUID {
        let index = document.components.count
        let position = GridPoint(x: (index % 8) * 80, y: (index / 8) * 80)
        let part = ComponentInstance(typeID: typeID, label: label, position: position, properties: properties)
        document.components.append(part)
        ids[label] = part.id
        return part.id
    }

    mutating func supply(_ label: String, _ volts: Double, ohms: Double = 0.01) {
        add("dc_voltage_source", label, ["voltage": .double(volts), "internalResistance": .double(ohms)])
    }

    mutating func resistor(_ label: String, _ ohms: Double, rating: Double = 1000) {
        add("resistor", label, ["resistance": .double(ohms), "powerRating": .double(rating)])
    }

    mutating func ground(_ label: String = "GND1") {
        add("ground", label)
    }

    func id(_ label: String) -> UUID {
        ids[label] ?? UUID()
    }

    func endpoint(_ reference: String) -> PinEndpoint {
        let pieces = reference.split(separator: ".", maxSplits: 1).map(String.init)
        return .componentPin(componentID: id(pieces[0]), pinID: pieces[1])
    }

    /// Joins every listed `"label.pin"` into one net.
    mutating func connect(_ references: String...) {
        join(references)
    }

    mutating func join(_ references: [String]) {
        guard let first = references.first else {
            return
        }
        for other in references.dropFirst() {
            document.wires.append(Wire(start: endpoint(first), end: endpoint(other)))
        }
    }

    mutating func set(_ label: String, _ key: String, _ value: PropertyValue) {
        guard let index = document.components.firstIndex(where: { $0.id == id(label) }) else {
            return
        }
        document.components[index].properties[key] = value
    }

    func solve() -> SimulationSnapshot {
        CircuitSimulator().solveDC(document: document)
    }

    /// Runs `duration` seconds of transient simulation and returns every snapshot.
    func run(_ duration: Double, dt: Double, simulator: CircuitSimulator = CircuitSimulator()) -> [SimulationSnapshot] {
        let steps = Int((duration / dt).rounded())
        return (0..<steps).map { _ in simulator.step(document: document, dt: dt) }
    }

    func voltage(_ reference: String, in snapshot: SimulationSnapshot) -> Double {
        let pieces = reference.split(separator: ".", maxSplits: 1).map(String.init)
        return snapshot.componentTelemetry[id(pieces[0])]?.pinVoltages[pieces[1]] ?? .nan
    }

    func reading(_ label: String, in snapshot: SimulationSnapshot) -> ComponentTelemetry {
        snapshot.componentTelemetry[id(label)] ?? ComponentTelemetry(voltageDrop: .nan, current: .nan)
    }
}

extension SimulationSnapshot {
    /// `true` when no number in the snapshot is NaN or infinite.
    var qaIsFinite: Bool {
        let telemetry = componentTelemetry.values.allSatisfy { reading in
            reading.voltageDrop.isFinite && reading.current.isFinite && reading.power.isFinite
                && reading.brightness.isFinite && reading.motorRPM.isFinite && reading.servoAngle.isFinite
                && reading.pinVoltages.values.allSatisfy(\.isFinite)
        }
        return telemetry
            && totalPowerWatts.isFinite
            && wireCurrents.values.allSatisfy(\.isFinite)
            && nodeVoltages.values.allSatisfy(\.isFinite)
    }
}

/// `true` when `value` is within `fraction` of `target`.
func qaClose(_ value: Double, _ target: Double, within fraction: Double) -> Bool {
    abs(value - target) <= abs(target) * fraction
}

let qaAllTypeIDs: [String] = ComponentCatalog.shared.allDescriptors.map(\.typeID)
