import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private func part(_ type: String, _ label: String, _ x: Int, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x * 20, y: 0), properties: properties)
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

private let ground = part("ground", "GND1", 50)

private func reading(_ snapshot: SimulationSnapshot, _ component: ComponentInstance) throws -> ComponentTelemetry {
    try #require(snapshot.componentTelemetry[component.id], "\(component.label)")
}

@Suite struct ReactiveAccuracyTests {
    /// 5 V step into a series RLC: f0 = 1 / (2π√(LC)), overshoot set by ζ = (R/2)·√(C/L).
    private func ring(_ method: IntegrationMethod) throws -> (peak: Double, frequency: Double) {
        let source = dc("V1", 5, 0)
        let r = resistor("R1", 10, 1)
        let l = part("inductor", "L1", 2, ["inductance": .double(0.01), "seriesResistance": .double(0.001)])
        let c = part("capacitor_ceramic", "C1", 3, ["capacitance": .double(1e-6)])
        let document = CircuitDocument(components: [source, r, l, c, ground], wires: [
            wire(source, "pos", r, "a"), wire(r, "b", l, "a"), wire(l, "b", c, "a"),
            wire(c, "b", source, "neg"), wire(source, "neg", ground, "gnd")
        ])
        let simulator = CircuitSimulator(options: SimulationOptions(integration: method, isAdaptive: false))
        let dt = 1.6e-5
        var values: [Double] = []
        for _ in 0..<400 {
            values.append(try reading(simulator.step(document: document, dt: dt), c).voltageDrop)
        }
        var crossings: [Double] = []
        for index in 1..<values.count where values[index - 1] < 5 && values[index] >= 5 {
            let fraction = (5 - values[index - 1]) / (values[index] - values[index - 1])
            crossings.append((Double(index) + fraction) * dt)
        }
        let first = try #require(crossings.first)
        let last = try #require(crossings.last)
        return (try #require(values.max()), crossings.count > 1 ? Double(crossings.count - 1) / (last - first) : 0)
    }

    @Test func trapezoidalRingingMatchesTheAnalyticSecondOrderResponse() throws {
        let damping = 10.001 / 2 * (1e-6 / 0.01).squareRoot()
        let natural = 1 / (2 * Double.pi * (0.01 * 1e-6).squareRoot())
        let damped = natural * (1 - damping * damping).squareRoot()
        let peak = 5 * (1 + exp(-damping * Double.pi / (1 - damping * damping).squareRoot()))
        let trapezoidal = try ring(.trapezoidal)
        #expect(abs(trapezoidal.peak - peak) / peak < 0.02, "\(trapezoidal.peak) vs \(peak)")
        #expect(abs(trapezoidal.frequency - damped) / damped < 0.01, "\(trapezoidal.frequency) vs \(damped)")
        // Backward Euler damps the same tank artificially.
        #expect(try ring(.backwardEuler).peak < trapezoidal.peak - 0.5)
    }

    @Test func aStepFarLongerThanThePeriodStillResolvesTheTank() throws {
        let source = dc("V1", 5, 0)
        let r = resistor("R1", 10, 1)
        let l = part("inductor", "L1", 2, ["inductance": .double(0.01), "seriesResistance": .double(0.001)])
        let c = part("capacitor_ceramic", "C1", 3, ["capacitance": .double(1e-6)])
        let probe = part("oscilloscope_probe", "CH1", 4)
        let document = CircuitDocument(components: [source, r, l, c, probe, ground], wires: [
            wire(source, "pos", r, "a"), wire(r, "b", l, "a"), wire(l, "b", c, "a"), wire(c, "a", probe, "probe"),
            wire(c, "b", source, "neg"), wire(source, "neg", ground, "gnd")
        ])
        // 2 ms is more than three periods of the 1.6 kHz tank.
        let snapshot = CircuitSimulator().step(document: document, dt: 0.002)
        let peak = try #require(snapshot.oscilloscopeHistory.compactMap { $0.values[probe.id] }.max())
        #expect(snapshot.isConverged)
        #expect(peak > 7.5 && peak < 10, "peak = \(peak)")
    }
}

@Suite struct RectifierTests {
    private func rectify(full: Bool) throws -> (low: Double, high: Double) {
        let source = part("function_generator", "FG1", 0, ["frequency": .double(50), "amplitude": .double(10)])
        let load = resistor("R1", 1_000, 2)
        let cap = part("capacitor_electrolytic", "C1", 3, ["capacitance": .double(100e-6)])
        let rectifier = full ? part("bridge_rectifier_db107", "BR1", 1) : part("diode", "D1", 1)
        var wires = [wire(load, "a", cap, "pos"), wire(load, "b", cap, "neg")]
        if full {
            wires += [
                wire(source, "pos", rectifier, "ac1"), wire(source, "neg", rectifier, "ac2"),
                wire(rectifier, "pos", load, "a"), wire(load, "b", rectifier, "neg"), wire(rectifier, "neg", ground, "gnd")
            ]
        } else {
            wires += [
                wire(source, "pos", rectifier, "anode"), wire(rectifier, "cathode", load, "a"),
                wire(load, "b", source, "neg"), wire(source, "neg", ground, "gnd")
            ]
        }
        let document = CircuitDocument(components: [source, rectifier, load, cap, ground], wires: wires)
        let simulator = CircuitSimulator()
        var values: [Double] = []
        for step in 0..<800 {
            let snapshot = simulator.step(document: document, dt: 0.000_25)
            #expect(snapshot.isConverged)
            if step >= 600 {
                values.append(try reading(snapshot, load).voltageDrop)
            }
        }
        return (try #require(values.min()), try #require(values.max()))
    }

    /// Ripple of a smoothed rectifier is close to I / (f·C), with f doubled for full wave.
    @Test(arguments: [false, true])
    func smoothingRippleFollowsTheDischargeRate(full: Bool) throws {
        let output = try rectify(full: full)
        let ripple = output.high - output.low
        let estimate = output.high / 1_000 / ((full ? 100 : 50) * 100e-6)
        #expect(output.high > (full ? 7.8 : 8.8) && output.high < 9.6, "peak = \(output.high)")
        #expect(ripple > 0.6 * estimate && ripple < 1.05 * estimate, "ripple = \(ripple), I/fC = \(estimate)")
    }
}

@Suite struct TransistorPhysicsTests {
    private func commonEmitter(supply: Double, baseOhms: Double, type: String = "npn_bjt") throws
        -> (base: Double, collector: Double, ic: Double, ib: Double) {
        let vcc = dc("VCC", supply, 0)
        let vbb = dc("VBB", 5, 1)
        let rc = resistor("RC", 1_000, 2)
        let rb = resistor("RB", baseOhms, 3)
        let q = part(type, "Q1", 4)
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [vcc, vbb, rc, rb, q, ground], wires: [
            wire(vcc, "pos", rc, "a"), wire(rc, "b", q, "collector"), wire(q, "emitter", ground, "gnd"),
            wire(vbb, "pos", rb, "a"), wire(rb, "b", q, "base"),
            wire(vcc, "neg", ground, "gnd"), wire(vbb, "neg", ground, "gnd")
        ]))
        #expect(snapshot.isConverged)
        let t = try reading(snapshot, q)
        let base = try #require(t.pinVoltages["base"])
        let collector = try #require(t.pinVoltages["collector"])
        return (base, collector, (supply - collector) / 1_000, (5 - base) / baseOhms)
    }

    @Test func commonEmitterBiasPointFollowsBeta() throws {
        let bias = try commonEmitter(supply: 12, baseOhms: 100_000)
        #expect(bias.base > 0.6 && bias.base < 0.72, "Vbe = \(bias.base)")
        #expect(abs(bias.ic / bias.ib - 100) < 0.5)
        #expect(abs(bias.collector - (12 - 100 * bias.ib * 1_000)) < 0.05)
    }

    @Test func strongDriveSaturates() throws {
        let bias = try commonEmitter(supply: 12, baseOhms: 1_000)
        #expect(bias.collector < 0.3)
        #expect(bias.ic / bias.ib < 10)
    }

    @Test func anUnpoweredCollectorIsNotAVoltageSource() throws {
        let bias = try commonEmitter(supply: 0, baseOhms: 10_000)
        #expect(bias.collector >= -0.001 && bias.collector < 0.05, "Vc = \(bias.collector)")
    }

    @Test func pnpMirrorsNPN() throws {
        let vcc = dc("VCC", 10, 0)
        let rb = resistor("RB", 100_000, 1)
        let rc = resistor("RC", 1_000, 2)
        let q = part("pnp_bjt", "Q1", 3)
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [vcc, rb, rc, q, ground], wires: [
            wire(vcc, "pos", q, "emitter"), wire(q, "base", rb, "a"), wire(rb, "b", ground, "gnd"),
            wire(q, "collector", rc, "a"), wire(rc, "b", ground, "gnd"), wire(vcc, "neg", ground, "gnd")
        ]))
        let t = try reading(snapshot, q)
        let base = try #require(t.pinVoltages["base"])
        let collector = try #require(t.pinVoltages["collector"])
        #expect(10 - base > 0.6 && 10 - base < 0.72)
        #expect(abs(collector / 1_000 / (base / 100_000) - 100) < 0.5)
    }

    private func mosfet(gate: Double, supply: Double, type: String = "n_mosfet") throws -> Double {
        let vdd = dc("VDD", supply, 0)
        let vg = dc("VG", gate, 1)
        let m = part(type, "M1", 2, ["kp": .double(0.02), "lambda": .double(0.02), "vThreshold": .double(2)])
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [vdd, vg, m, ground], wires: [
            wire(vdd, "pos", m, "drain"), wire(m, "source", ground, "gnd"), wire(vg, "pos", m, "gate"),
            wire(vdd, "neg", ground, "gnd"), wire(vg, "neg", ground, "gnd")
        ]))
        #expect(snapshot.isConverged)
        return try reading(snapshot, m).current
    }

    @Test(arguments: [4.0, 8.0, 12.0])
    func saturationCurrentIsNearlyFlat(vds: Double) throws {
        let expected = 0.5 * 0.02 * 4 * (1 + 0.02 * vds)
        #expect(abs(try mosfet(gate: 4, supply: vds) - expected) < 1e-6)
    }

    @Test func triodeCurrentFollowsTheSquareLaw() throws {
        let expected = 0.02 * (2 * 0.5 - 0.5 * 0.5 * 0.5) * (1 + 0.02 * 0.5)
        #expect(abs(try mosfet(gate: 4, supply: 0.5) - expected) < 1e-6)
    }

    @Test func bodyDiodeConductsInReverse() throws {
        let source = dc("V1", 5, 0)
        let r = resistor("R1", 1_000, 1)
        let m = part("n_mosfet", "M1", 2)
        // Source above drain with the gate tied to the source: only the body diode can carry current.
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [source, r, m, ground], wires: [
            wire(source, "pos", r, "a"), wire(r, "b", m, "source"), wire(m, "gate", m, "source"),
            wire(m, "drain", ground, "gnd"), wire(source, "neg", ground, "gnd")
        ]))
        let drop = try #require(try reading(snapshot, m).pinVoltages["source"])
        #expect(drop > 0.45 && drop < 0.8, "Vf = \(drop)")
    }

    @Test func pChannelSwitchesAHighSideLoad() throws {
        func load(gate: Double) throws -> Double {
            let vdd = dc("VDD", 10, 0)
            let vg = dc("VG", gate, 1)
            let m = part("p_mosfet", "M1", 2)
            let r = resistor("R1", 1_000, 3)
            let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [vdd, vg, m, r, ground], wires: [
                wire(vdd, "pos", m, "source"), wire(m, "drain", r, "a"), wire(r, "b", ground, "gnd"),
                wire(vg, "pos", m, "gate"), wire(vdd, "neg", ground, "gnd"), wire(vg, "neg", ground, "gnd")
            ]))
            #expect(snapshot.isConverged)
            return try reading(snapshot, r).voltageDrop
        }
        #expect(try load(gate: 0) > 9.9)
        #expect(try load(gate: 10) < 0.01)
    }
}

@Suite struct CoupledInductorTests {
    private func circuit(_ source: ComponentInstance) -> (document: CircuitDocument, load: ComponentInstance) {
        let transformer = part("transformer_ac", "T1", 1, ["primaryTurns": .double(100), "secondaryTurns": .double(200)])
        let load = resistor("R1", 10_000, 2)
        let document = CircuitDocument(components: [source, transformer, load, ground], wires: [
            wire(source, "pos", transformer, "p1"), wire(transformer, "p2", source, "neg"),
            wire(source, "neg", ground, "gnd"), wire(transformer, "s1", load, "a"),
            wire(transformer, "s2", load, "b"), wire(transformer, "s2", ground, "gnd")
        ])
        return (document, load)
    }

    @Test func directCurrentDoesNotCross() throws {
        let (document, load) = circuit(dc("V1", 10, 0))
        let snapshot = CircuitSimulator().solveDC(document: document)
        #expect(abs(try reading(snapshot, load).voltageDrop) < 1e-6)
    }

    @Test func alternatingCurrentStepsUp() throws {
        let (document, load) = circuit(part("function_generator", "FG1", 0, ["frequency": .double(100), "amplitude": .double(5)]))
        let simulator = CircuitSimulator()
        var peak = 0.0
        for step in 0..<400 {
            let snapshot = simulator.step(document: document, dt: 0.000_25)
            if step >= 300 {
                peak = max(peak, abs(try reading(snapshot, load).voltageDrop))
            }
        }
        #expect(abs(peak - 10) < 0.2, "peak = \(peak)")
    }
}

@Suite struct EventTimingTests {
    @Test func astable555MatchesTheTextbookFrequency() throws {
        let vcc = dc("VCC", 5, 0)
        let timer = part("timer_555", "U1", 1)
        let r1 = resistor("R1", 1_000, 2)
        let r2 = resistor("R2", 10_000, 3)
        let c = part("capacitor_ceramic", "C1", 4, ["capacitance": .double(1e-6)])
        let probe = part("oscilloscope_probe", "CH1", 5)
        let document = CircuitDocument(components: [vcc, timer, r1, r2, c, probe, ground], wires: [
            wire(vcc, "pos", timer, "vcc"), wire(vcc, "pos", timer, "rst"), wire(timer, "gnd", ground, "gnd"),
            wire(vcc, "neg", ground, "gnd"), wire(vcc, "pos", r1, "a"), wire(r1, "b", timer, "dis"),
            wire(timer, "dis", r2, "a"), wire(r2, "b", timer, "thr"), wire(timer, "thr", timer, "trig"),
            wire(timer, "thr", c, "a"), wire(c, "b", ground, "gnd"), wire(timer, "out", probe, "probe")
        ])
        let simulator = CircuitSimulator()
        var rises: [Double] = []
        var wasHigh = true
        // 0.5 ms frames against a period of about 14.6 ms.
        for _ in 0..<300 {
            let snapshot = simulator.step(document: document, dt: 0.000_5)
            let isHigh = (snapshot.oscilloscopeHistory.last?.values[probe.id] ?? 0) > 2.5
            if isHigh && !wasHigh {
                rises.append(snapshot.time)
            }
            wasHigh = isHigh
        }
        let first = try #require(rises.first)
        let last = try #require(rises.last)
        let frequency = Double(rises.count - 1) / (last - first)
        let expected = 1.44 / ((1_000 + 2 * 10_000) * 1e-6)
        #expect(abs(frequency - expected) / expected < 0.02, "\(frequency) vs \(expected)")
    }

    @Test func tenPercentPWMLightsAnLEDDimly() throws {
        let board = part("raspberry_pi_4", "RPI1", 0, ["script": .string("PWM 17 10")])
        let r = resistor("R1", 330, 1)
        let led = part("led_red", "LED1", 2)
        let document = CircuitDocument(components: [board, r, led, ground], wires: [
            wire(board, "pin6", ground, "gnd"), wire(board, "gpio17", r, "a"),
            wire(r, "b", led, "anode"), wire(led, "cathode", ground, "gnd")
        ])
        let simulator = CircuitSimulator()
        var brightness: [Double] = []
        for _ in 0..<10 {
            brightness.append(try reading(simulator.step(document: document), led).brightness)
        }
        // Full drive is about 3.6 mA, or 0.18 of full brightness, so a tenth of that is about 0.018.
        #expect(brightness.allSatisfy { $0 > 0.008 && $0 < 0.04 }, "\(brightness)")
    }

    /// Twelve inverters in a row settle within a single solution.
    @Test func deepGateChainsSettle() throws {
        let vcc = dc("VCC", 5, 0)
        let chips = [part("ic_74hc04", "U1", 1), part("ic_74hc04", "U2", 2)]
        var wires = [wire(vcc, "neg", ground, "gnd")]
        for chip in chips {
            wires += [wire(vcc, "pos", chip, "vcc"), wire(vcc, "neg", chip, "gnd")]
        }
        wires.append(wire(chips[0], "1a", vcc, "neg"))
        for (index, chip) in chips.enumerated() {
            for gate in 1..<6 {
                wires.append(wire(chip, "\(gate)y", chip, "\(gate + 1)a"))
            }
            if index == 0 {
                wires.append(wire(chip, "6y", chips[1], "1a"))
            }
        }
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [vcc, ground] + chips, wires: wires))
        #expect(snapshot.isConverged)
        #expect(try #require(try reading(snapshot, chips[1]).pinVoltages["6y"]) < 0.1)
        #expect(!snapshot.diagnostics.contains { $0.message.contains("toggling") })
    }

    @Test func logicOutputsDrawTheirLoadFromTheSupply() throws {
        let vcc = dc("VCC", 5, 0)
        let gate = part("ic_74hc04", "U1", 1)
        let load = resistor("R1", 450, 2)
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [vcc, gate, load, ground], wires: [
            wire(vcc, "pos", gate, "vcc"), wire(vcc, "neg", gate, "gnd"), wire(vcc, "neg", ground, "gnd"),
            wire(gate, "1a", ground, "gnd"), wire(gate, "1y", load, "a"), wire(load, "b", ground, "gnd")
        ]))
        #expect(abs(try reading(snapshot, vcc).current - 0.01) < 1e-5)
    }
}

@Suite struct DiagnosticTests {
    @Test func aFloatingNodeIsNamedAndStaysFinite() throws {
        let source = dc("V1", 5, 0)
        let load = resistor("R1", 1_000, 1)
        let a = resistor("R8", 1_000, 2)
        let b = resistor("R9", 1_000, 3)
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [source, load, a, b, ground], wires: [
            wire(source, "pos", load, "a"), wire(load, "b", ground, "gnd"), wire(source, "neg", ground, "gnd"),
            wire(a, "a", b, "a"), wire(a, "b", b, "b")
        ]))
        #expect(snapshot.diagnostics.contains { $0.message.contains("Floating") && $0.message.contains("R8") })
        #expect(snapshot.nodeVoltages.values.allSatisfy { $0.isFinite })
    }

    @Test func aSingularMatrixIsReportedNotSilentlyZeroed() {
        var a = [[1.0, 1.0], [1.0, 1.0]]
        var b = [1.0, 1.0]
        let solution = LinearSolver.solve(&a, &b)
        #expect(solution.singular == [1])
        #expect(solution.values.allSatisfy { $0.isFinite })
    }
}
