import CircuitCore
@testable import CircuitEngine
import Foundation
import Testing

/// Editing a running circuit: redrawing it changes nothing, rewiring it does.
@Suite struct CircuitEditContinuityTests {
    private let source = ComponentInstance(
        typeID: "dc_voltage_source", label: "V1", position: .zero,
        properties: ["voltage": .double(5), "internalResistance": .double(0.001)]
    )
    private let resistor = ComponentInstance(
        typeID: "resistor", label: "R1", position: GridPoint(x: 20, y: 0), properties: ["resistance": .double(1_000)]
    )
    private let capacitor = ComponentInstance(
        typeID: "capacitor_electrolytic", label: "C1", position: GridPoint(x: 40, y: 0), properties: ["capacitance": .double(1e-4)]
    )
    private let ground = ComponentInstance(typeID: "ground", label: "GND", position: GridPoint(x: 60, y: 0))

    private func pin(_ part: ComponentInstance, _ id: String) -> PinEndpoint {
        .componentPin(componentID: part.id, pinID: id)
    }

    /// Every call makes new wires, as redrawing them would.
    private func circuit(drivenFrom drive: PinEndpoint, resistorY: Int = 0) -> CircuitDocument {
        var moved = resistor
        moved.position.y = resistorY
        return CircuitDocument(components: [source, moved, capacitor, ground], wires: [
            Wire(start: drive, end: pin(resistor, "a")),
            Wire(start: pin(resistor, "b"), end: pin(capacitor, "pos")),
            Wire(start: pin(capacitor, "neg"), end: pin(ground, "gnd")),
            Wire(start: pin(source, "neg"), end: pin(ground, "gnd"))
        ])
    }

    private func volts(_ snapshot: SimulationSnapshot) -> Double {
        snapshot.componentTelemetry[capacitor.id]?.voltageDrop ?? .nan
    }

    @Test func redrawingDoesNotDisturbTheSimulation() {
        let still = CircuitSimulator()
        let edited = CircuitSimulator()
        let document = circuit(drivenFrom: pin(source, "pos"))
        for step in 1...10 {
            let expected = volts(still.step(document: document, dt: 0.02))
            let actual = volts(edited.step(document: circuit(drivenFrom: pin(source, "pos"), resistorY: step * 2), dt: 0.02))
            #expect(actual == expected)
        }
    }

    @Test func rewiringStartsAnAccurateDischarge() {
        let simulator = CircuitSimulator()
        let charging = circuit(drivenFrom: pin(source, "pos"))
        var before = 0.0
        for _ in 0..<50 { before = volts(simulator.step(document: charging, dt: 0.02)) }
        #expect(abs(before - 5) < 0.01)
        // The time constant is 0.1 s.
        let after = volts(simulator.step(document: circuit(drivenFrom: pin(ground, "gnd")), dt: 0.1))
        #expect(abs(after - before * exp(-1)) < 0.03)
    }
}
