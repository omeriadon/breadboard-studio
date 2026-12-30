import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private func part(_ type: String, _ label: String, _ x: Int, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x * 12, y: 0), properties: properties)
}

private func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
    Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
}

private func dc(_ label: String, _ volts: Double, _ x: Int) -> ComponentInstance {
    part("dc_voltage_source", label, x, ["voltage": .double(volts), "internalResistance": .double(0.001)])
}

private func resistor(_ label: String, _ ohms: Double, _ x: Int) -> ComponentInstance {
    part("resistor", label, x, ["resistance": .double(ohms), "powerRating": .double(10)])
}

private let ground = part("ground", "GND1", 90)

private func solve(_ components: [ComponentInstance], _ wires: [Wire]) -> SimulationSnapshot {
    CircuitSimulator().solveDC(document: CircuitDocument(components: components + [ground], wires: wires))
}

private func reading(_ snapshot: SimulationSnapshot, _ component: ComponentInstance) throws -> ComponentTelemetry {
    try #require(snapshot.componentTelemetry[component.id], "\(component.label)")
}

/// Source -> resistor -> two-terminal junction -> ground.
private func seriesJunction(type: String, volts: Double, ohms: Double, reversed: Bool = false) throws
    -> (snapshot: SimulationSnapshot, junction: ComponentTelemetry, resistor: ComponentTelemetry) {
    let v = dc("V1", volts, 0)
    let r = resistor("R1", ohms, 1)
    let d = part(type, "D1", 2)
    let (top, bottom) = reversed ? ("cathode", "anode") : ("anode", "cathode")
    let snapshot = solve([v, r, d], [
        wire(v, "pos", r, "a"), wire(r, "b", d, top), wire(d, bottom, v, "neg"), wire(v, "neg", ground, "gnd")
    ])
    return (snapshot, try reading(snapshot, d), try reading(snapshot, r))
}

/// 5 V collector supply with a 1 kΩ load; the base is driven through `baseOhms`.
private func npnStage(input: Double, baseOhms: Double) throws -> (snapshot: SimulationSnapshot, q: ComponentTelemetry) {
    let vcc = dc("VCC", 5, 0)
    let vin = dc("VIN", input, 1)
    let rc = resistor("RC", 1_000, 2)
    let rb = resistor("RB", baseOhms, 3)
    let q = part("npn_bjt", "Q1", 4)
    let snapshot = solve([vcc, vin, rc, rb, q], [
        wire(vcc, "pos", rc, "a"), wire(rc, "b", q, "collector"), wire(q, "emitter", ground, "gnd"),
        wire(vin, "pos", rb, "a"), wire(rb, "b", q, "base"),
        wire(vcc, "neg", ground, "gnd"), wire(vin, "neg", ground, "gnd")
    ])
    return (snapshot, try reading(snapshot, q))
}

@Suite struct NonlinearDevicePhysicsTests {
    @Test(arguments: [220.0, 330.0, 1_000.0, 4_700.0])
    func ledCurrentIsSetByTheSeriesResistor(ohms: Double) throws {
        let result = try seriesJunction(type: "led_red", volts: 5, ohms: ohms)
        let vf = result.junction.voltageDrop
        let current = result.junction.current
        #expect(result.snapshot.isConverged)
        #expect(vf > 1.8 && vf < 2.1, "Vf = \(vf)")
        #expect(abs(current - (5 - vf) / ohms) < 1e-6)
        #expect(abs(result.resistor.current - current) < 1e-9)
        #expect(abs(result.resistor.voltageDrop + vf - 5) < 1e-4)
    }

    @Test func ledForwardVoltageRisesWithCurrent() throws {
        let weak = try seriesJunction(type: "led_red", volts: 5, ohms: 4_700).junction
        let strong = try seriesJunction(type: "led_red", volts: 5, ohms: 150).junction
        #expect(strong.current > 10 * weak.current)
        #expect(strong.voltageDrop > weak.voltageDrop)
        #expect(strong.brightness > weak.brightness)
    }

    @Test func diodeConductsForwardAndBlocksReverse() throws {
        let forward = try seriesJunction(type: "diode", volts: 5, ohms: 1_000)
        #expect(forward.junction.voltageDrop > 0.55 && forward.junction.voltageDrop < 0.75)
        #expect(abs(forward.junction.current - (5 - forward.junction.voltageDrop) / 1_000) < 1e-6)

        let reverse = try seriesJunction(type: "diode", volts: 5, ohms: 1_000, reversed: true)
        #expect(reverse.snapshot.isConverged)
        #expect(abs(reverse.junction.current) < 1e-7)
        // The blocking diode takes the whole supply.
        #expect(abs(reverse.junction.voltageDrop + 5) < 1e-3)
    }

    @Test(arguments: [8.0, 12.0, 20.0])
    func zenerHoldsItsBreakdownVoltageAcrossSupplies(volts: Double) throws {
        let result = try seriesJunction(type: "zener_diode", volts: volts, ohms: 470, reversed: true)
        let zener = -result.junction.voltageDrop
        #expect(result.snapshot.isConverged)
        #expect(abs(zener - 5.1) < 0.3, "Vz = \(zener)")
        #expect(abs(-result.junction.current - (volts - zener) / 470) < 1e-6)
    }

    @Test(arguments: [0.0, 0.2])
    func npnBelowCutoffLeavesCollectorHigh(input: Double) throws {
        let stage = try npnStage(input: input, baseOhms: 1_000)
        #expect(stage.snapshot.isConverged)
        #expect(try #require(stage.q.pinVoltages["collector"]) > 4.9)
        #expect(stage.q.current < 1e-4)
        #expect(!stage.q.isActive)
    }

    /// A silicon transistor at Vbe = 0.4 V draws microamps at most.
    @Test func npnAtPointFourVoltsStaysOff() throws {
        let stage = try npnStage(input: 0.4, baseOhms: 100)
        let collector = try #require(stage.q.pinVoltages["collector"])
        let vbe = try #require(stage.q.pinVoltages["base"])
        #expect(stage.snapshot.isConverged)
        #expect(vbe > 0.35 && vbe < 0.45)
        #expect(collector > 4.5, "collector = \(collector) V at Vbe = \(vbe) V")
    }

    @Test func npnSaturatesWithStrongBaseDrive() throws {
        let stage = try npnStage(input: 5, baseOhms: 10_000)
        let collector = try #require(stage.q.pinVoltages["collector"])
        #expect(stage.snapshot.isConverged)
        #expect(collector > 0.02 && collector < 0.3, "VCE(sat) = \(collector)")
        #expect(abs(stage.q.current - (5 - collector) / 1_000) < 1e-5)
    }

    @Test func npnInActiveRegionMultipliesBaseCurrentByBeta() throws {
        let stage = try npnStage(input: 2, baseOhms: 100_000)
        let base = try #require(stage.q.pinVoltages["base"])
        let collector = try #require(stage.q.pinVoltages["collector"])
        let baseCurrent = (2 - base) / 100_000
        #expect(stage.snapshot.isConverged)
        #expect(collector > 1 && collector < 4.5)
        #expect(abs(stage.q.current / baseCurrent - 100) < 1)
    }

    @Test(arguments: [(0.0, false), (1.5, false), (1.99, false), (3.5, true), (5.0, true)])
    func mosfetSwitchesAtItsThreshold(gate: Double, conducts: Bool) throws {
        let vdd = dc("VDD", 5, 0)
        let vg = dc("VG", gate, 1)
        let load = resistor("RD", 100, 2)
        let m = part("n_mosfet", "M1", 3, ["vThreshold": .double(2), "rdsOn": .double(0.2)])
        let snapshot = solve([vdd, vg, load, m], [
            wire(vdd, "pos", load, "a"), wire(load, "b", m, "drain"), wire(m, "source", ground, "gnd"),
            wire(vg, "pos", m, "gate"), wire(vdd, "neg", ground, "gnd"), wire(vg, "neg", ground, "gnd")
        ])
        let q = try reading(snapshot, m)
        let drain = try #require(q.pinVoltages["drain"])
        #expect(snapshot.isConverged)
        if conducts {
            // Level 1 triode region. Kp follows from Rds(on) at a 10 V drive: 1 / (0.2 × 8).
            let overdrive = gate - 2
            let expected = 0.625 * (overdrive * drain - drain * drain / 2) * (1 + 0.01 * drain)
            #expect(drain < overdrive)
            #expect(abs(q.current - expected) < 1e-6)
            #expect(abs(q.current - (5 - drain) / 100) < 1e-6)
        } else {
            #expect(q.current < 1e-6)
            #expect(drain > 4.999)
        }
    }

    @Test(arguments: [(2.0, 3.0, 12.0), (3.0, 2.0, 0.0)])
    func opAmpComparatorSwingsToTheRails(minus: Double, plus: Double, expected: Double) throws {
        let supply = dc("V+", 12, 0)
        let vp = dc("VP", plus, 1)
        let vn = dc("VN", minus, 2)
        let u = part("op_amp", "U1", 3)
        let snapshot = solve([supply, vp, vn, u], [
            wire(supply, "pos", u, "vcc"), wire(u, "vee", ground, "gnd"), wire(supply, "neg", ground, "gnd"),
            wire(vp, "pos", u, "inPos"), wire(vn, "pos", u, "inNeg"),
            wire(vp, "neg", ground, "gnd"), wire(vn, "neg", ground, "gnd")
        ])
        #expect(snapshot.isConverged)
        #expect(abs(try reading(snapshot, u).voltageDrop - expected) < 1e-3)
    }

    /// Gain −Rf/Rin on ±12 V rails, clipping once the ideal output passes a rail.
    @Test(arguments: [(0.5, -5.0), (-0.8, 8.0), (3.0, -12.0), (-3.0, 12.0)])
    func invertingAmplifierHasGainMinusTenAndClips(input: Double, expected: Double) throws {
        let vPlus = dc("V+", 12, 0)
        let vMinus = dc("V-", 12, 1)
        let vin = dc("VIN", input, 2)
        let rin = resistor("RIN", 1_000, 3)
        let rf = resistor("RF", 10_000, 4)
        let u = part("op_amp", "U1", 5)
        let snapshot = solve([vPlus, vMinus, vin, rin, rf, u], [
            wire(vPlus, "pos", u, "vcc"), wire(vPlus, "neg", ground, "gnd"),
            wire(vMinus, "pos", ground, "gnd"), wire(vMinus, "neg", u, "vee"),
            wire(vin, "neg", ground, "gnd"), wire(vin, "pos", rin, "a"),
            wire(rin, "b", u, "inNeg"), wire(u, "inNeg", rf, "a"), wire(rf, "b", u, "out"),
            wire(u, "inPos", ground, "gnd")
        ])
        let out = try reading(snapshot, u).voltageDrop
        #expect(snapshot.isConverged)
        // 1 % covers finite open-loop gain; clipped outputs sag slightly across the 75 Ω output.
        #expect(abs(out - expected) < abs(expected) * 0.01, "out = \(out)")
    }

    @Test(arguments: [100.0, 1_000.0, 10_000.0, 1_000_000.0])
    func loadedDividerMatchesTheParallelFormula(load: Double) throws {
        let v = dc("V1", 10, 0)
        let top = resistor("R1", 10_000, 1)
        let bottom = resistor("R2", 10_000, 2)
        let rl = resistor("RL", load, 3)
        let snapshot = solve([v, top, bottom, rl], [
            wire(v, "pos", top, "a"), wire(top, "b", bottom, "a"), wire(top, "b", rl, "a"),
            wire(bottom, "b", v, "neg"), wire(rl, "b", v, "neg"), wire(v, "neg", ground, "gnd")
        ])
        let parallel = 1 / (1 / 10_000.0 + 1 / load)
        let expected = 10 * parallel / (10_000 + parallel)
        let t = try reading(snapshot, top)
        let b = try reading(snapshot, bottom)
        let l = try reading(snapshot, rl)
        #expect(abs(l.voltageDrop - expected) < 1e-5)
        #expect(abs(t.current - b.current - l.current) < 1e-9, "KCL at the tap")
        #expect(abs(snapshot.totalPowerWatts - (t.power + b.power + l.power)) < 1e-6)
    }
}

@Suite struct TransientPhysicsTests {
    private struct Charge {
        var time: [Double] = []
        var voltage: [Double] = []
        var current: [Double] = []
    }

    /// 5 V into 1 kΩ and 100 µF (τ = 0.1 s).
    private func charge(
        dt: Double,
        duration: Double,
        options: SimulationOptions = SimulationOptions()
    ) throws -> Charge {
        let v = dc("V1", 5, 0)
        let r = resistor("R1", 1_000, 1)
        let c = part("capacitor_ceramic", "C1", 2, ["capacitance": .double(100e-6)])
        let document = CircuitDocument(components: [v, r, c, ground], wires: [
            wire(v, "pos", r, "a"), wire(r, "b", c, "a"), wire(c, "b", v, "neg"), wire(v, "neg", ground, "gnd")
        ])
        let simulator = CircuitSimulator(options: options)
        var result = Charge()
        for _ in 0..<Int((duration / dt).rounded()) {
            let snapshot = simulator.step(document: document, dt: dt)
            let reading = try #require(snapshot.componentTelemetry[c.id])
            result.time.append(snapshot.time)
            result.voltage.append(reading.voltageDrop)
            result.current.append(reading.current)
        }
        return result
    }

    @Test func capacitorFollowsTheExponentialChargingCurve() throws {
        let run = try charge(dt: 0.000_2, duration: 0.5)
        for (index, voltage) in run.voltage.enumerated() {
            #expect(abs(voltage - 5 * (1 - exp(-run.time[index] / 0.1))) < 0.01)
            #expect(abs(run.current[index] - (5 - voltage) / 1_000) < 1e-6)
        }
        #expect(zip(run.voltage, run.voltage.dropFirst()).allSatisfy { $0 < $1 })
        #expect(run.voltage.allSatisfy { $0 < 5 })
    }

    /// Backward Euler is first order: a tenth of the step gives about a tenth of the error.
    @Test func integrationErrorShrinksWithTheTimeStep() throws {
        func error(_ dt: Double) throws -> Double {
            let options = SimulationOptions(integration: .backwardEuler, isAdaptive: false)
            let run = try charge(dt: dt, duration: 0.1, options: options)
            return abs(try #require(run.voltage.last) - 5 * (1 - exp(-1)))
        }
        let ratio = try error(0.005) / error(0.000_5)
        #expect(ratio > 8 && ratio < 12, "ratio = \(ratio)")
    }

    @Test func inductorCurrentRisesWithTheLOverRTimeConstant() throws {
        let v = dc("V1", 5, 0)
        let r = resistor("R1", 100, 1)
        let l = part("inductor", "L1", 2, ["inductance": .double(1), "seriesResistance": .double(0.001)])
        let document = CircuitDocument(components: [v, r, l, ground], wires: [
            wire(v, "pos", r, "a"), wire(r, "b", l, "a"), wire(l, "b", v, "neg"), wire(v, "neg", ground, "gnd")
        ])
        let simulator = CircuitSimulator()
        var currents: [Double] = []
        for _ in 0..<500 { // 5 τ at τ = 10 ms
            let snapshot = simulator.step(document: document, dt: 0.000_1)
            currents.append(try #require(snapshot.componentTelemetry[l.id]).current)
        }
        #expect(abs(currents[99] - 0.05 * (1 - exp(-1))) < 0.000_3)
        #expect(abs(currents[499] - 0.05 * (1 - exp(-5))) < 0.000_3)
        #expect(zip(currents, currents.dropFirst()).allSatisfy { $0 < $1 })
    }
}

@Suite struct FaultPhysicsTests {
    private func fused(load: Double, fuse: ComponentInstance, source: ComponentInstance, resistorPart: ComponentInstance) -> CircuitDocument {
        var r = resistorPart
        r.properties["resistance"] = .double(load)
        return CircuitDocument(components: [source, fuse, r, ground], wires: [
            wire(source, "pos", fuse, "a"), wire(fuse, "b", r, "a"), wire(r, "b", source, "neg"),
            wire(source, "neg", ground, "gnd")
        ])
    }

    @Test func fuseHoldsUnderRatingThenBlowsLatchesAndCanBeReplaced() throws {
        let v = dc("V1", 5, 0)
        var f = part("fuse", "F1", 1, ["maxCurrent": .double(0.5)])
        let r = resistor("R1", 100, 2)
        let simulator = CircuitSimulator()

        func step(load: Double) throws -> (snapshot: SimulationSnapshot, fuse: ComponentTelemetry) {
            let snapshot = simulator.step(document: fused(load: load, fuse: f, source: v, resistorPart: r))
            return (snapshot, try reading(snapshot, f))
        }

        let healthy = try step(load: 11) // 0.45 A
        #expect(!healthy.fuse.isBlown)
        #expect(abs(healthy.fuse.current - 5 / 11.011) < 1e-3)

        let overload = try step(load: 5) // 1 A
        #expect(overload.fuse.isBlown)
        #expect(abs(overload.fuse.current) < 1e-6)
        #expect(overload.snapshot.diagnostics.contains { $0.severity == .error && $0.componentID == f.id })

        let restored = try step(load: 100)
        #expect(restored.fuse.isBlown, "removing the overload must not heal a fuse")
        #expect(abs(restored.fuse.voltageDrop - 5) < 1e-3)

        f.properties["blown"] = .bool(true)
        #expect(try step(load: 100).fuse.isBlown)
        f.properties["blown"] = .bool(false)
        let replaced = try step(load: 100)
        #expect(!replaced.fuse.isBlown)
        #expect(abs(replaced.fuse.current - 0.05) < 1e-4)
    }

    @Test func shortCircuitAcrossASourceIsDiagnosed() throws {
        let v = part("dc_voltage_source", "V1", 0, ["voltage": .double(9), "internalResistance": .double(0.5)])
        let snapshot = solve([v], [wire(v, "pos", v, "neg"), wire(v, "neg", ground, "gnd")])
        #expect(abs(try reading(snapshot, v).current - 18) < 1e-6)
        #expect(try reading(snapshot, v).isOvercurrent)
        #expect(snapshot.diagnostics.contains { $0.componentID == v.id && $0.message.contains("short circuit") })
    }

    @Test func overloadedResistorAndOverdrivenLEDAreDiagnosed() throws {
        let v = dc("V1", 12, 0)
        let r = part("resistor", "R1", 1, ["resistance": .double(10), "powerRating": .double(0.25)])
        let led = part("led_red", "LED1", 2)
        let snapshot = solve([v, r, led], [
            wire(v, "pos", r, "a"), wire(r, "b", led, "anode"), wire(led, "cathode", v, "neg"),
            wire(v, "neg", ground, "gnd")
        ])
        #expect(snapshot.diagnostics.contains { $0.componentID == r.id && $0.message.contains("power rating") })
        #expect(snapshot.diagnostics.contains { $0.componentID == led.id && $0.message.contains("current rating") })
    }
}
