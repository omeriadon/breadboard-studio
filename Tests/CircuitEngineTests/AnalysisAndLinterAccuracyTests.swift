import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private func part(_ type: String, _ label: String, _ x: Int, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x * 40, y: 0), properties: properties)
}

private func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
    Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
}

private func dc(_ label: String, _ volts: Double, _ x: Int) -> ComponentInstance {
    part("dc_voltage_source", label, x, ["voltage": .double(volts), "internalResistance": .double(0.001)])
}

private func resistor(_ label: String, _ ohms: Double, _ x: Int) -> ComponentInstance {
    part("resistor", label, x, ["resistance": .double(ohms)])
}

private let ground = part("ground", "GND1", 30)

@Suite struct AnalyzerAccuracyTests {
    @Test func rcLowPassBodeResponseMatchesTheory() throws {
        let v = dc("V1", 0, 0)
        let r = resistor("R1", 1_000, 1)
        let c = part("capacitor_ceramic", "C1", 2, ["capacitance": .double(1e-6)])
        let document = CircuitDocument(components: [v, r, c, ground], wires: [
            wire(v, "pos", r, "a"), wire(r, "b", c, "a"), wire(c, "b", v, "neg"), wire(v, "neg", ground, "gnd")
        ])
        let original = document
        let result = CircuitAnalyzer.runFrequencySweep(
            document: document, sourceComponentID: v.id, startHz: 1, endHz: 100_000,
            pointsPerDecade: 20, probeComponentID: c.id
        )
        let corner = 1 / (2 * Double.pi * 1e-3)
        let cutoff = try #require(result.cutoffHz)
        #expect(abs(cutoff - corner) < 0.5, "fc = \(cutoff)")
        #expect(result.points.count == 101)
        for point in result.points {
            let ratio = point.frequencyHz / corner
            #expect(abs(point.gainDB + 10 * log10(1 + ratio * ratio)) < 0.02, "\(point.frequencyHz) Hz")
            #expect(abs(point.phaseDegrees + atan(ratio) * 180 / .pi) < 0.1, "\(point.frequencyHz) Hz")
        }
        #expect(document == original)
    }

    @Test func rcHighPassMirrorsTheLowPass() throws {
        let v = dc("V1", 0, 0)
        let c = part("capacitor_ceramic", "C1", 1, ["capacitance": .double(1e-6)])
        let r = resistor("R1", 1_000, 2)
        let document = CircuitDocument(components: [v, c, r, ground], wires: [
            wire(v, "pos", c, "a"), wire(c, "b", r, "a"), wire(r, "b", v, "neg"), wire(v, "neg", ground, "gnd")
        ])
        let result = CircuitAnalyzer.runFrequencySweep(
            document: document, sourceComponentID: v.id, startHz: 1, endHz: 100_000,
            pointsPerDecade: 10, probeComponentID: r.id
        )
        #expect(abs(try #require(result.cutoffHz) - 159.155) < 0.5)
        #expect(try #require(result.points.first).gainDB < -40)
        #expect(abs(try #require(result.points.last).gainDB) < 0.01)
        #expect(zip(result.points, result.points.dropFirst()).allSatisfy { $0.gainDB < $1.gainDB })
    }

    @Test func dcSweepOfAnLEDIsMonotonicWithASharpKnee() throws {
        let v = dc("V1", 0, 0)
        let r = resistor("R1", 330, 1)
        let led = part("led_red", "LED1", 2)
        let document = CircuitDocument(components: [v, r, led, ground], wires: [
            wire(v, "pos", r, "a"), wire(r, "b", led, "anode"), wire(led, "cathode", v, "neg"),
            wire(v, "neg", ground, "gnd")
        ])
        let points = CircuitAnalyzer.runDCSweep(
            document: document, componentID: v.id, propertyKey: "voltage",
            start: 0, end: 9, steps: 37, probeComponentID: led.id
        )
        try #require(points.count == 37)
        #expect(points.first?.inputValue == 0 && points.last?.inputValue == 9)
        #expect(zip(points, points.dropFirst()).allSatisfy {
            $0.outputVoltage <= $1.outputVoltage + 1e-6 && $0.outputCurrent <= $1.outputCurrent + 1e-9
        })
        for point in points {
            #expect(abs(point.outputCurrent - (point.inputValue - point.outputVoltage) / 330) < 1e-5,
                    "Vs = \(point.inputValue)")
            if point.inputValue <= 1.5 {
                #expect(point.outputCurrent < 1e-5)
            }
        }
        #expect(try #require(points.last).outputVoltage < 2.2)
    }

    @Test(arguments: [
        ("ic_74hc00", [true, true, true, false]),
        ("ic_74hc86", [false, true, true, false])
    ])
    func truthTableWithSwitchInputs(chip: String, expected: [Bool]) throws {
        let vcc = dc("VCC", 5, 0)
        let gate = part(chip, "U1", 1)
        let switches = [part("switch_spst", "A", 2), part("switch_spst", "B", 3)]
        let pulls = [resistor("RA", 10_000, 4), resistor("RB", 10_000, 5)]
        let probe = part("logic_probe", "Y", 6)
        var wires = [
            wire(vcc, "pos", gate, "vcc"), wire(vcc, "neg", gate, "gnd"), wire(vcc, "neg", ground, "gnd"),
            wire(gate, "1y", probe, "in")
        ]
        for ((input, pull), pin) in zip(zip(switches, pulls), ["1a", "1b"]) {
            wires += [wire(vcc, "pos", input, "a"), wire(input, "b", gate, pin),
                      wire(input, "b", pull, "a"), wire(pull, "b", ground, "gnd")]
        }
        let document = CircuitDocument(components: [vcc, gate, probe, ground] + switches + pulls, wires: wires)
        let table = try #require(CircuitAnalyzer.generateTruthTable(
            document: document, inputComponentIDs: switches.map(\.id), outputProbeIDs: [probe.id]
        ))
        #expect(table.rows.map(\.inputs) == [[false, false], [false, true], [true, false], [true, true]])
        #expect(table.rows.map { $0.outputs[0] } == expected)
    }

    @Test func truthTableOfADiscreteTransistorInverter() throws {
        let vcc = dc("VCC", 5, 0)
        let input = dc("IN", 0, 1)
        let rc = resistor("RC", 1_000, 2)
        let rb = resistor("RB", 10_000, 3)
        let q = part("npn_bjt", "Q1", 4)
        let probe = part("logic_probe", "Y", 5)
        let document = CircuitDocument(components: [vcc, input, rc, rb, q, probe, ground], wires: [
            wire(vcc, "pos", rc, "a"), wire(rc, "b", q, "collector"), wire(q, "emitter", ground, "gnd"),
            wire(input, "pos", rb, "a"), wire(rb, "b", q, "base"), wire(q, "collector", probe, "in"),
            wire(vcc, "neg", ground, "gnd"), wire(input, "neg", ground, "gnd")
        ])
        let table = try #require(CircuitAnalyzer.generateTruthTable(
            document: document, inputComponentIDs: [input.id], outputProbeIDs: [probe.id]
        ))
        #expect(table.rows.map { $0.outputs[0] } == [true, false])
    }

    private func samples(count: Int, rate: Double, _ signal: (Double) -> Double) -> (UUID, [OscilloscopeSample]) {
        let probe = UUID()
        return (probe, (0..<count).map {
            let time = Double($0) / rate
            return OscilloscopeSample(time: time, values: [probe: signal(time)])
        })
    }

    @Test func spectrumPeaksAt100HzSampledAt1024Hz() throws {
        let (probe, history) = samples(count: 1_024, rate: 1_024) { 2 * sin(2 * .pi * 100 * $0) }
        let result = try #require(SpectrumAnalyzer.analyze(history: history, probeID: probe))
        #expect(result.bins.count == 513)
        let peak = try #require(result.bins.max { $0.amplitudeV < $1.amplitudeV })
        #expect(peak.frequencyHz == 100)
        #expect(abs(peak.amplitudeV - 2) < 0.01)
        #expect(abs(result.fundamentalHz - 100) < 0.05)
        #expect(result.thdPercent < 0.1)
        #expect(result.bins.filter { abs($0.frequencyHz - 100) > 3 }.allSatisfy { $0.amplitudeV < 0.001 })
    }

    @Test func spectrumSeparatesDCFundamentalAndHarmonic() throws {
        let (probe, history) = samples(count: 1_024, rate: 1_024) {
            1.5 + sin(2 * .pi * 64 * $0) + 0.1 * sin(2 * .pi * 192 * $0)
        }
        let result = try #require(SpectrumAnalyzer.analyze(history: history, probeID: probe))
        #expect(abs(result.bins[0].amplitudeV - 1.5) < 0.001)
        #expect(abs(result.bins[64].amplitudeV - 1) < 0.001)
        #expect(abs(result.bins[192].amplitudeV - 0.1) < 0.001)
        #expect(abs(result.thdPercent - 10) < 0.1)
    }
}

@Suite struct LinterAccuracyTests {
    private func check(_ components: [ComponentInstance], _ wires: [Wire]) -> (lint: [SimulationDiagnostic], sim: [SimulationDiagnostic]) {
        let document = CircuitDocument(components: components, wires: wires)
        let snapshot = CircuitSimulator().solveDC(document: document)
        return (CircuitLinter.lint(document: document, snapshot: snapshot), snapshot.diagnostics)
    }

    @Test func cleanLEDCircuitHasNoFindings() {
        let v = dc("V1", 5, 0)
        let r = resistor("R1", 330, 1)
        let led = part("led_red", "LED1", 2)
        let result = check([v, r, led, ground], [
            wire(v, "pos", r, "a"), wire(r, "b", led, "anode"), wire(led, "cathode", v, "neg"),
            wire(v, "neg", ground, "gnd")
        ])
        #expect(result.lint.isEmpty, "\(result.lint.map(\.message))")
        #expect(result.sim.isEmpty, "\(result.sim.map(\.message))")
    }

    @Test func missingGroundIsOnlyInformational() {
        let v = dc("V1", 5, 0)
        let r = resistor("R1", 330, 1)
        let result = check([v, r], [wire(v, "pos", r, "a"), wire(r, "b", v, "neg")])
        #expect(result.sim.map(\.severity) == [.info])
        #expect(result.sim.first?.message.contains("No ground") == true)
        #expect(result.lint.isEmpty)
    }

    @Test(arguments: [
        ("switch_spst", true, true), ("switch_spst", false, false),
        ("fuse", false, true), ("fuse", true, false)
    ])
    func shortThroughAPartDependsOnItsState(type: String, state: Bool, isShort: Bool) {
        let v = dc("V1", 5, 0)
        let key = type == "fuse" ? "blown" : "closed"
        let link = part(type, "X1", 1, [key: .bool(state)])
        let result = check([v, link, ground], [
            wire(v, "pos", link, "a"), wire(link, "b", v, "neg"), wire(v, "neg", ground, "gnd")
        ])
        #expect(result.lint.contains { $0.severity == .error && $0.message.contains("short-circuited") } == isShort,
                "\(result.lint.map(\.message))")
    }

    @Test func ammeterAcrossASupplyIsAShort() {
        let v = dc("V1", 5, 0)
        let meter = part("ammeter", "AM1", 1)
        let result = check([v, meter, ground], [
            wire(v, "pos", meter, "pos"), wire(meter, "neg", v, "neg"), wire(v, "neg", ground, "gnd")
        ])
        #expect(result.lint.contains { $0.componentID == v.id && $0.severity == .error })
    }

    @Test func unresistedLEDIsReportedAgainstTheLED() {
        let v = dc("V1", 5, 0)
        let led = part("led_red", "LED1", 1)
        let result = check([v, led, ground], [
            wire(v, "pos", led, "anode"), wire(led, "cathode", v, "neg"), wire(v, "neg", ground, "gnd")
        ])
        #expect(result.lint.contains { $0.componentID == led.id && $0.severity == .error })
    }

    @Test func reverseBiasedLEDAcrossASupplyIsNotCalledAShortOrUnresisted() {
        let v = dc("V1", 5, 0)
        let led = part("led_red", "LED1", 1)
        let result = check([v, led, ground], [
            wire(v, "pos", led, "cathode"), wire(led, "anode", v, "neg"), wire(v, "neg", ground, "gnd")
        ])
        #expect(result.lint.isEmpty, "\(result.lint.map(\.message))")
    }
}

@Suite struct BoardScriptAccuracyTests {
    /// A Pico with a 1 kΩ load on GP0.
    private struct Rig {
        var board: ComponentInstance
        var load = resistor("R1", 1_000, 2)
        let simulator = CircuitSimulator()

        init(script: String) {
            board = part("raspberry_pi_pico", "PICO", 0, ["script": .string(script)])
        }

        func step(dt: Double) throws -> (volts: Double, diagnostics: [SimulationDiagnostic]) {
            let descriptor = try #require(ComponentCatalog.shared.descriptor(for: board.typeID))
            let pin = try #require(BoardScriptEngine.pinID(for: "GP0", in: descriptor))
            let gnd = try #require(descriptor.pins.first { $0.role == .ground })
            let document = CircuitDocument(components: [board, load, ground], wires: [
                wire(board, pin, load, "a"), wire(load, "b", ground, "gnd"), wire(board, gnd.id, ground, "gnd")
            ])
            let snapshot = simulator.step(document: document, dt: dt)
            #expect(snapshot.isConverged)
            let reading = try #require(snapshot.componentTelemetry[load.id])
            return (reading.voltageDrop, snapshot.diagnostics)
        }
    }

    /// 3.3 V behind the 33 Ω output resistance into 1 kΩ.
    private let high = 3.3 * 1_000 / 1_033

    @Test func toggleScriptDrivesASquareWaveWithoutDrift() throws {
        let rig = Rig(script: "TOGGLE GP0\nWAIT 100\nLOOP")
        var levels: [Bool] = []
        for _ in 0..<200 { // 5 s at 25 ms
            let volts = try rig.step(dt: 0.025).volts
            #expect(abs(volts) < 1e-6 || abs(volts - high) < 1e-3)
            levels.append(volts > 1.65)
        }
        let edges = levels.indices.dropFirst().filter { levels[$0] != levels[$0 - 1] }
        #expect(edges.count >= 48)
        #expect(zip(edges, edges.dropFirst()).allSatisfy { $1 - $0 == 4 }, "\(edges)")
    }

    @Test func brokenLinesAreReportedWithNumbersAndValidLinesStillRun() throws {
        let rig = Rig(script: "HIGH GP0\nBLINK GP0\nPWM GP0 150\nWAIT -5")
        let result = try rig.step(dt: 0.01)
        let messages = result.diagnostics.filter { $0.componentID == rig.board.id }.map(\.message)
        for line in 2...4 {
            #expect(messages.contains { $0.contains("script line \(line):") }, "line \(line): \(messages)")
        }
        #expect(!messages.contains { $0.contains("script line 1:") })
        #expect(abs(result.volts - high) < 1e-3)
    }

    @Test func editingTheScriptRestartsItAndReleasesOldOutputs() throws {
        var rig = Rig(script: "HIGH GP0\nWAIT 100000")
        #expect(abs(try rig.step(dt: 0.01).volts - high) < 1e-3)
        rig.board.properties["script"] = .string("LOW GP0")
        #expect(abs(try rig.step(dt: 0.01).volts) < 1e-6)
    }
}
