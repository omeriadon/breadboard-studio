import CircuitCore
import CircuitEngine
import Foundation
import Testing

@Suite("Coverage: probes, traces and overload warnings")
struct ProbingCoverageTests {
    private let part = ComponentInstance(typeID: "resistor", label: "R1", position: .zero)

    private var document: CircuitDocument {
        CircuitDocument(components: [part])
    }

    private var pin: PinEndpoint {
        .componentPin(componentID: part.id, pinID: "1")
    }

    private func snapshot(_ time: Double, volts: Double) -> SimulationSnapshot {
        SimulationSnapshot(
            time: time,
            componentTelemetry: [part.id: ComponentTelemetry(current: volts / 100, pinVoltages: ["1": volts])]
        )
    }

    @Test("A probe reads the part's pin, and falls back to the node and then the wire")
    func nodeVoltageSources() throws {
        let junction = PinEndpoint.gridJunction(GridPoint(x: 9, y: 9))
        let wire = Wire(start: junction, end: pin)
        let document = CircuitDocument(components: [part], wires: [wire])
        let node = ProbeNode.endpoint(junction)

        let fromWire = SimulationSnapshot(wireTelemetry: [wire.id: WireTelemetry(voltage: 2)])
        #expect(node.voltage(in: fromWire, document: document) == 2)
        #expect(ProbeNode.wire(wire.id).voltage(in: fromWire, document: document) == 2)

        let fromNode = SimulationSnapshot(nodeVoltages: [GridPoint(x: 9, y: 9): 3])
        #expect(node.voltage(in: fromNode, document: document) == 3)
        #expect(ProbeNode.endpoint(pin).voltage(in: snapshot(0, volts: 5), document: document) == 5)
        #expect(node.voltage(in: .empty, document: document) == nil)
    }

    @Test("Probe names read like a schematic, and a deleted target reads as unknown")
    func names() {
        let junction = PinEndpoint.gridJunction(GridPoint(x: 2, y: 3))
        let wire = Wire(start: junction, end: pin)
        let document = CircuitDocument(components: [part], wires: [wire])
        let pinName = ProbeNode.endpoint(pin).name(in: document)
        #expect(pinName.hasPrefix("R1."))
        #expect(ProbeNode.wire(wire.id).name(in: document) == pinName)
        #expect(ProbeNode.endpoint(junction).name(in: document) == "2,3")
        #expect(ProbeNode.wire(UUID()).name(in: document) == "?")
        #expect(ProbeNode.endpoint(.componentPin(componentID: UUID(), pinID: "1")).name(in: document) == "?")
    }

    @Test("Each quantity has its unit, title and value")
    func quantities() {
        let node = ProbeNode.endpoint(pin)
        let other = ProbeNode.endpoint(.componentPin(componentID: part.id, pinID: "2"))
        let reading = SimulationSnapshot(
            componentTelemetry: [
                part.id: ComponentTelemetry(current: 0.5, power: 1, pinVoltages: ["1": 7, "2": 4])
            ]
        )
        let voltage = ProbeQuantity.voltage(node)
        let difference = ProbeQuantity.differential(plus: node, minus: other)
        let current = ProbeQuantity.current(componentID: part.id)
        let power = ProbeQuantity.power(componentID: part.id)

        #expect([voltage.unit, difference.unit, current.unit, power.unit] == ["V", "V", "A", "W"])
        #expect(voltage.value(in: reading, document: document) == 7)
        #expect(difference.value(in: reading, document: document) == 3)
        #expect(current.value(in: reading, document: document) == 0.5)
        #expect(power.value(in: reading, document: document) == 1)
        #expect(current.title(in: document) == "I(R1)")
        #expect(power.title(in: document) == "P(R1)")
        #expect(voltage.title(in: document).hasPrefix("V(R1."))
        #expect(difference.title(in: document).contains(")-V("))
        #expect(difference.value(in: .empty, document: document) == nil)
    }

    @Test("The snapshot ring stays within capacity, replaces a repeated time and restarts on rewind")
    func ring() {
        var ring = SnapshotRing(capacity: 3)
        for time in 1...5 {
            ring.append(snapshot(Double(time), volts: 1))
        }
        #expect(ring.snapshots.map(\.time) == [3, 4, 5])
        ring.append(snapshot(5, volts: 9))
        #expect(ring.snapshots.map(\.time) == [3, 4, 5])
        #expect(ring.samples(of: .voltage(.endpoint(pin)), document: document).last?.value == 9)
        ring.append(snapshot(0, volts: 1))
        #expect(ring.snapshots.map(\.time) == [0])
        ring.clear()
        #expect(ring.snapshots.isEmpty)
    }

    @Test("A new trace starts with what was already solved, and colours are not repeated")
    func recorder() {
        var recorder = ProbeRecorder(depth: 4)
        for time in 1...3 {
            recorder.record(snapshot(Double(time), volts: Double(time)), document: document)
        }
        let voltage = recorder.add(.voltage(.endpoint(pin)), document: document)
        #expect(recorder.add(.voltage(.endpoint(pin)), document: document) == voltage)
        #expect(recorder.channels.count == 1)
        #expect(recorder.channels[0].samples.map(\.value) == [1, 2, 3])
        recorder.add(.current(componentID: part.id), document: document)
        #expect(Set(recorder.channels.map(\.colorName)).count == 2)

        for time in 4...8 {
            recorder.record(snapshot(Double(time), volts: Double(time)), document: document)
        }
        recorder.record(snapshot(8, volts: 80), document: document)
        #expect(recorder.channels[0].samples.map(\.time) == [5, 6, 7, 8])
        #expect(recorder.channels[0].samples.last?.value == 80)

        recorder.clearSamples()
        #expect(recorder.channels.count == 2)
        #expect(recorder.channels.allSatisfy { $0.samples.isEmpty })
        recorder.remove(id: voltage)
        #expect(recorder.channels.count == 1)
        recorder.removeAll()
        #expect(recorder.channels.isEmpty)
    }

    private func overload(
        _ kind: SymbolKind,
        current: Double = 0,
        power: Double = 0,
        blown: Bool = false,
        properties: [String: PropertyValue] = [:]
    ) -> ComponentOverload? {
        var component = part
        component.properties = properties
        return OverloadDetector.overload(
            for: component,
            symbolKind: kind,
            telemetry: ComponentTelemetry(current: current, isBlown: blown),
            power: power
        )
    }

    @Test("A resistor warns above its own rating")
    func resistorOverload() {
        #expect(overload(.resistor, power: 0.25) == nil)
        #expect(overload(.resistor, power: 0.3)?.limit == 0.25)
        #expect(overload(.resistor, power: 0.3, properties: ["powerRating": .double(0.5)]) == nil)
        #expect(overload(.resistor, power: 0.3)?.message == "Overload: 0.30 W > 0.25 W")
    }

    @Test("An LED warns on current in either direction")
    func ledOverload() {
        #expect(overload(.led, current: 0.02) == nil)
        #expect(overload(.led, current: -0.05)?.message == "Overload: 50 mA > 30 mA")
        #expect(overload(.led, current: 0.05)?.ratio ?? 0 > 1.6)
    }

    @Test("Chips share a dissipation limit")
    func chipOverload() {
        #expect(overload(.timer555, power: 0.5) == nil)
        #expect(overload(.timer555, power: 0.6)?.unit == "W")
    }

    @Test("A part its own model calls blown warns without a number, and no reading means no warning")
    func blownAndMissing() {
        #expect(overload(.capacitorCeramic, blown: true)?.message == "Overload: rating exceeded")
        #expect(overload(.capacitorCeramic) == nil)
        #expect(OverloadDetector.overload(for: part, symbolKind: .resistor, telemetry: nil, power: 100) == nil)
    }
}
