import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

// MARK: - Helpers

private func part(_ type: String, _ label: String, x: Int, y: Int, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x, y: y), properties: properties)
}

private func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
    Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
}

private extension CircuitDocument {
    func id(_ label: String) -> UUID { components.first { $0.label == label }!.id }

    mutating func set(_ label: String, _ key: String, _ value: PropertyValue) {
        let index = components.firstIndex { $0.label == label }!
        components[index].properties[key] = value
    }
}

private extension SimulationSnapshot {
    func reading(_ doc: CircuitDocument, _ label: String) -> ComponentTelemetry {
        componentTelemetry[doc.id(label)]!
    }
}

/// Source + two resistors to ground.
private func divider() -> CircuitDocument {
    let v = part("dc_voltage_source", "V1", x: 0, y: 0, ["voltage": .double(10), "internalResistance": .double(0.001)])
    let r1 = part("resistor", "R1", x: 10, y: 0, ["resistance": .double(1000)])
    let r2 = part("resistor", "R2", x: 20, y: 0, ["resistance": .double(3000)])
    let g = part("ground", "GND1", x: 0, y: 10)
    return CircuitDocument(components: [v, r1, r2, g], wires: [
        wire(v, "pos", r1, "a"), wire(r1, "b", r2, "a"), wire(r2, "b", v, "neg"), wire(v, "neg", g, "gnd")
    ])
}

// MARK: - Tests

@Suite struct CircuitEngineTests {
    @Test func voltageDividerObeysOhmsLaw() {
        let doc = divider()
        let snap = CircuitSimulator().solveDC(document: doc)
        let r1 = snap.reading(doc, "R1"), r2 = snap.reading(doc, "R2")
        #expect(snap.isConverged)
        #expect(abs(r1.current - 0.0025) < 1e-6)
        #expect(abs(r1.voltageDrop - 2.5) < 1e-3)
        #expect(abs(r2.voltageDrop - 7.5) < 1e-3)
        #expect(abs(snap.totalPowerWatts - 0.025) < 1e-5)
        // Wire currents follow the loop from start to end.
        for w in doc.wires.prefix(3) {
            #expect(abs(snap.wireTelemetry[w.id]!.current - 0.0025) < 1e-6)
        }
    }

    @Test func missingGroundFallsBackToSourceNegative() {
        var doc = divider()
        doc.removeComponents(ids: [doc.id("GND1")])
        let snap = CircuitSimulator().solveDC(document: doc)
        #expect(snap.diagnostics.contains { $0.severity == .info })
        #expect(abs(snap.reading(doc, "R2").pinVoltages["a"]! - 7.5) < 1e-3)
    }

    @Test func shortedSourceReportsPositiveCurrentAndWarns() {
        let v = part("dc_voltage_source", "V1", x: 0, y: 0, ["voltage": .double(5), "internalResistance": .double(1)])
        let doc = CircuitDocument(components: [v], wires: [wire(v, "pos", v, "neg")])
        let snap = CircuitSimulator().solveDC(document: doc)
        #expect(abs(snap.reading(doc, "V1").current - 5) < 1e-6)
        #expect(abs(abs(snap.wireTelemetry[doc.wires[0].id]!.current) - 5) < 1e-6)
        #expect(snap.diagnostics.contains { $0.severity == .warning })
    }

    @Test func breadboardLEDFollowsSwitch() {
        var doc = TemplateLibrary.makeBreadboardLED()
        let simulator = CircuitSimulator()
        let on = simulator.step(document: doc)
        let led = on.reading(doc, "LED1")
        #expect(on.isConverged)
        #expect(led.current > 0.018 && led.current < 0.023)
        #expect(led.brightness > 0.9)
        #expect(!led.isOvercurrent)
        #expect(abs(on.reading(doc, "VM1").voltageDrop - led.voltageDrop) < 1e-6)

        doc.set("SW1", "closed", .bool(false))
        let off = simulator.step(document: doc)
        #expect(off.isConverged)
        #expect(off.reading(doc, "LED1").brightness < 0.001)
        #expect(abs(off.reading(doc, "LED1").current) < 1e-6)
    }

    @Test func raspberryPiDrivesHighAndBlinks() {
        let doc = TemplateLibrary.makeRaspberryPiBreadboard()
        let simulator = CircuitSimulator()
        var led1: [Double] = [], led2: [Double] = []
        for _ in 0..<40 { // 2 s at 50 ms
            let snap = simulator.step(document: doc, dt: 0.05)
            #expect(snap.isConverged)
            led1.append(snap.reading(doc, "LED1").current)
            led2.append(snap.reading(doc, "LED2").current)
        }
        #expect(led1.allSatisfy { $0 > 0.003 && $0 < 0.008 })
        #expect(led2.contains { $0 > 0.002 })
        #expect(led2.contains { abs($0) < 1e-5 })
        let toggles = zip(led2, led2.dropFirst()).filter { ($0 > 0.001) != ($1 > 0.001) }.count
        #expect(toggles >= 3)
    }

    @Test func rcCapacitorChargesExponentially() {
        let doc = TemplateLibrary.makeRCCharging()
        let simulator = CircuitSimulator()
        var voltages: [Double] = []
        var last = SimulationSnapshot.empty
        for _ in 0..<900 { // 0.9 s at 1 ms, inside the first high half-cycle
            last = simulator.step(document: doc, dt: 0.001)
            voltages.append(last.reading(doc, "C1").voltageDrop)
        }
        #expect(zip(voltages, voltages.dropFirst()).allSatisfy { $0 <= $1 })
        // One time constant (R·C = 220 ms) reaches about 63 % of 5 V.
        #expect(abs(voltages[219] - 3.16) < 0.05)
        #expect(voltages[899] > 4.85 && voltages[899] < 5.0)
        #expect(last.oscilloscopeHistory.count == 400)
        simulator.reset()
        #expect(simulator.step(document: doc, dt: 0.001).reading(doc, "C1").voltageDrop < 0.05)
    }

    @Test func npnTransistorSwitchesCollectorCurrent() {
        var doc = TemplateLibrary.makeNPNTransistorSwitch()
        let simulator = CircuitSimulator()
        let on = simulator.step(document: doc)
        #expect(on.isConverged)
        let q = on.reading(doc, "Q1")
        #expect(q.current > 0.015 && q.current < 0.025)
        // Ebers-Moll saturation sits in the tens to low hundreds of millivolts.
        #expect(q.voltageDrop > 0.02 && q.voltageDrop < 0.3)
        #expect(on.reading(doc, "LED1").brightness > 0.75)

        doc.set("SW1", "closed", .bool(false))
        let off = simulator.step(document: doc)
        #expect(off.isConverged)
        #expect(off.reading(doc, "Q1").current < 1e-5)
        #expect(off.reading(doc, "LED1").brightness < 0.001)
    }

    @Test func customICMatchesDiscreteResistor() {
        let inner = part("resistor", "R", x: 0, y: 0, ["resistance": .double(1000)])
        let sub = SubcircuitDefinition(
            name: "Wrapped R",
            components: [inner],
            wires: [],
            pinMappings: [
                SubcircuitPinMapping(externalPinID: "in", externalLabel: "IN", internalComponentID: inner.id, internalPinID: "a", side: .left),
                SubcircuitPinMapping(externalPinID: "out", externalLabel: "OUT", internalComponentID: inner.id, internalPinID: "b", side: .right)
            ]
        )
        let discrete = divider()
        var doc = discrete
        let v = doc.components[0], r2 = doc.components[2], g = doc.components[3]
        let ic = part(sub.typeID, "IC1", x: 10, y: 0)
        doc.subcircuits = [sub]
        doc.components = [v, ic, r2, g]
        doc.wires = [wire(v, "pos", ic, "in"), wire(ic, "out", r2, "a"), wire(r2, "b", v, "neg"), wire(v, "neg", g, "gnd")]

        let simulator = CircuitSimulator()
        let a = simulator.solveDC(document: discrete)
        let b = simulator.solveDC(document: doc)
        #expect(abs(a.reading(discrete, "R2").current - b.reading(doc, "R2").current) < 1e-12)
        #expect(abs(b.reading(doc, "IC1").pinVoltages["out"]! - 7.5) < 1e-3)
        #expect(abs(b.reading(doc, "IC1").power - a.reading(discrete, "R1").power) < 1e-12)
    }

    @Test func fuseBlowsAndStaysOpen() {
        var doc = divider()
        doc.set("R1", "resistance", .double(1))
        doc.set("R2", "resistance", .double(1))
        let fuse = part("fuse", "F1", x: 30, y: 0, ["maxCurrent": .double(0.5)])
        let v = doc.components[0], r1 = doc.components[1]
        doc.components.append(fuse)
        doc.wires[0] = wire(v, "pos", fuse, "a")
        doc.wires.append(wire(fuse, "b", r1, "a"))
        let snap = CircuitSimulator().step(document: doc)
        #expect(snap.reading(doc, "F1").isBlown)
        #expect(abs(snap.reading(doc, "R1").current) < 1e-6)
    }

    @Test func opAmpFollowerTracksInput() {
        let v = part("dc_voltage_source", "V1", x: 0, y: 0, ["voltage": .double(12)])
        let ref = part("dc_voltage_source", "V2", x: 0, y: 10, ["voltage": .double(3)])
        let u = part("op_amp", "U1", x: 20, y: 0)
        let g = part("ground", "GND1", x: 0, y: 30)
        let doc = CircuitDocument(components: [v, ref, u, g], wires: [
            wire(v, "pos", u, "vcc"), wire(v, "neg", g, "gnd"), wire(u, "vee", g, "gnd"),
            wire(ref, "neg", g, "gnd"), wire(ref, "pos", u, "inPos"), wire(u, "out", u, "inNeg")
        ])
        let snap = CircuitSimulator().solveDC(document: doc)
        #expect(snap.isConverged)
        #expect(abs(snap.reading(doc, "U1").voltageDrop - 3) < 0.01)
    }

    @Test func everyCatalogComponentSimulatesUnwired() {
        let components = ComponentCatalog.shared.allDescriptors.enumerated().map { index, d in
            part(d.typeID, "X\(index)", x: index * 20, y: 0)
        }
        let doc = CircuitDocument(components: components)
        let simulator = CircuitSimulator()
        let snap = simulator.step(document: doc)
        #expect(snap.isConverged)
        #expect(snap.componentTelemetry.count == components.count)
        #expect(snap.nodeVoltages.values.allSatisfy { $0.isFinite })
        #expect(!snap.diagnostics.contains { $0.severity == .error })
    }
}
