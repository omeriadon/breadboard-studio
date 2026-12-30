import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private func part(_ type: String, _ label: String, x: Int, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x, y: 0), properties: properties)
}

private func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
    Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
}

private func dc(_ label: String, _ volts: Double, x: Int) -> ComponentInstance {
    part("dc_voltage_source", label, x: x, ["voltage": .double(volts), "internalResistance": .double(0.001)])
}

private func resistor(_ label: String, _ ohms: Double, x: Int) -> ComponentInstance {
    part("resistor", label, x: x, ["resistance": .double(ohms)])
}

private let ground = part("ground", "GND1", x: 900)

/// A powered chip whose named inputs are each driven by their own 0 V or 5 V source.
private struct Bench {
    var chip: ComponentInstance
    var sources: [String: ComponentInstance] = [:]
    var wires: [Wire] = []
    let supply = dc("VCC", 5, x: 100)
    private let simulator = CircuitSimulator()
    private var snapshot = SimulationSnapshot.empty

    init(_ type: String, inputs: [String]) {
        chip = part(type, "U1", x: 0)
        wires = [
            wire(supply, "pos", chip, "vcc"),
            wire(supply, "neg", chip, "gnd"),
            wire(supply, "neg", ground, "gnd")
        ]
        for (index, pin) in inputs.enumerated() {
            let source = dc(pin, 0, x: 200 + index * 10)
            sources[pin] = source
            wires += [wire(source, "pos", chip, pin), wire(source, "neg", supply, "neg")]
        }
    }

    mutating func set(_ pin: String, _ isHigh: Bool) {
        sources[pin]?.properties["voltage"] = .double(isHigh ? 5 : 0)
    }

    mutating func step() {
        let document = CircuitDocument(components: [chip, supply, ground] + Array(sources.values), wires: wires)
        snapshot = simulator.step(document: document, dt: 0.01)
    }

    func isHigh(_ pin: String) -> Bool {
        (snapshot.componentTelemetry[chip.id]?.pinVoltages[pin] ?? 0) > 2.5
    }

    /// Settles, raises the clock, then lowers it again.
    mutating func pulse(_ clock: String) {
        set(clock, false)
        step()
        set(clock, true)
        step()
        set(clock, false)
        step()
    }

    func value(_ pins: [String]) -> Int {
        pins.enumerated().reduce(0) { $0 | (isHigh($1.element) ? 1 << $1.offset : 0) }
    }
}

@Suite struct DigitalLogicSimulationTests {
    @Test func registryHasEveryModel() {
        let registry = SimulationStampRegistry()
        for descriptor in DigitalLogicPack().descriptors {
            #expect(registry.model(for: descriptor.simulationModelID) != nil, "\(descriptor.typeID)")
        }
    }

    @Test(arguments: [
        ("ic_74hc00", [true, true, true, false]),
        ("ic_74hc08", [false, false, false, true]),
        ("ic_74hc32", [false, true, true, true]),
        ("ic_74hc86", [false, true, true, false]),
        ("ic_74hc02", [true, false, false, false])
    ])
    func gatesFollowTheirTruthTables(type: String, expected: [Bool]) {
        for gate in 1...4 {
            var bench = Bench(type, inputs: ["\(gate)a", "\(gate)b"])
            for state in 0..<4 {
                bench.set("\(gate)a", state & 2 != 0)
                bench.set("\(gate)b", state & 1 != 0)
                bench.step()
                #expect(bench.isHigh("\(gate)y") == expected[state], "\(type) gate \(gate) state \(state)")
            }
        }
    }

    @Test func flipFlopLatchesOnlyOnTheRisingEdge() {
        var bench = Bench("ic_74hc74", inputs: ["1d", "1clk", "1set", "1rst"])
        bench.set("1set", true)
        bench.set("1rst", true)
        bench.step()
        #expect(!bench.isHigh("1q"))
        #expect(bench.isHigh("1nq"))

        bench.set("1d", true)
        bench.step()
        #expect(!bench.isHigh("1q"))
        bench.set("1clk", true)
        bench.step()
        #expect(bench.isHigh("1q"))

        // D may change while the clock stays high or falls.
        bench.set("1d", false)
        bench.step()
        bench.set("1clk", false)
        bench.step()
        #expect(bench.isHigh("1q"))

        bench.set("1rst", false)
        bench.step()
        #expect(!bench.isHigh("1q"))
        bench.set("1rst", true)
        bench.set("1set", false)
        bench.step()
        #expect(bench.isHigh("1q"))
    }

    @Test func shiftRegisterShiftsThenLatches() {
        var bench = Bench("ic_74hc595", inputs: ["ser", "srclk", "rclk"])
        let outputs = (0...7).map { "q\($0)" }
        let pattern = 0b1011_0010
        for bit in (0...7).reversed() {
            bench.set("ser", pattern & (1 << bit) != 0)
            bench.pulse("srclk")
        }
        #expect(bench.value(outputs) == 0)
        bench.pulse("rclk")
        #expect(bench.value(outputs) == pattern)
        #expect(bench.isHigh("q7s"))
    }

    @Test func counterCountsFromZeroToFifteen() {
        var bench = Bench("ic_74hc161", inputs: ["clk", "clr"])
        let outputs = ["q0", "q1", "q2", "q3"]
        bench.set("clr", true)
        bench.step()
        for expected in 1...15 {
            bench.pulse("clk")
            #expect(bench.value(outputs) == expected)
            #expect(bench.isHigh("rco") == (expected == 15))
        }
        bench.pulse("clk")
        #expect(bench.value(outputs) == 0)
        bench.pulse("clk")
        bench.set("clr", false)
        bench.step()
        #expect(bench.value(outputs) == 0)
    }

    @Test func decoderPullsOneOutputLow() {
        var bench = Bench("ic_74hc138", inputs: ["a0", "a1", "a2"])
        let outputs = (0...7).map { "y\($0)" }
        for address in 0..<8 {
            for bit in 0..<3 {
                bench.set("a\(bit)", address & (1 << bit) != 0)
            }
            bench.step()
            #expect(bench.value(outputs) == 0xFF ^ (1 << address))
        }
    }

    @Test(arguments: zip(0...10, [
        "abcdef", "bc", "abdeg", "abcdg", "bcfg", "acdfg", "cdefg", "abc", "abcdefg", "abcfg", ""
    ]))
    func bcdDecoderLightsTheDigit(value: Int, segments: String) {
        var bench = Bench("ic_cd4511", inputs: ["in_a", "in_b", "in_c", "in_d"])
        for (bit, pin) in ["in_a", "in_b", "in_c", "in_d"].enumerated() {
            bench.set(pin, value & (1 << bit) != 0)
        }
        bench.step()
        let lit = ["a", "b", "c", "d", "e", "f", "g"].filter { bench.isHigh($0) }.joined()
        #expect(lit == segments)
    }

    @Test func bcdDecoderHoldsWhileLatched() {
        var bench = Bench("ic_cd4511", inputs: ["in_a", "le"])
        bench.set("in_a", true)
        bench.step()
        bench.set("le", true)
        bench.step()
        bench.set("in_a", false)
        bench.step()
        #expect(!bench.isHigh("a"))
        #expect(bench.isHigh("b"))
    }

    @Test func logicProbeReadsEveryState() throws {
        let supply = dc("V1", 5, x: 0)
        let probe = part("logic_probe", "LP1", x: 20)
        let simulator = CircuitSimulator()
        func level(_ wires: [Wire]) -> LogicLevel? {
            let document = CircuitDocument(components: [supply, probe, ground], wires: wires + [wire(supply, "neg", ground, "gnd")])
            return simulator.step(document: document, dt: 0.1).componentTelemetry[probe.id]?.logicLevel
        }
        #expect(level([]) == .floating)
        #expect(level([wire(supply, "pos", probe, "in")]) == .high)
        simulator.reset()
        #expect(level([wire(supply, "neg", probe, "in")]) == .low)
    }

    @Test func clockPulsesAndTheProbeSeesIt() {
        let clock = part("clock_generator", "CLK1", x: 0, ["frequencyHz": .double(2), "voltage": .string("3.3V")])
        let probe = part("logic_probe", "LP1", x: 20)
        let document = CircuitDocument(
            components: [clock, probe, ground],
            wires: [wire(clock, "out", probe, "in"), wire(clock, "gnd", ground, "gnd")]
        )
        let simulator = CircuitSimulator()
        var levels: Set<LogicLevel> = []
        var peak = 0.0
        for _ in 0..<100 {
            let reading = simulator.step(document: document, dt: 0.02).componentTelemetry[probe.id]
            peak = max(peak, reading?.voltageDrop ?? 0)
            if let level = reading?.logicLevel {
                levels.insert(level)
            }
        }
        #expect(abs(peak - 3.3) < 0.01)
        #expect(levels.contains(.pulse))
    }
}

@Suite struct BoardScriptEngineTests {
    /// Runs a board for `seconds` and returns the pin voltages at each 10 ms step.
    private func run(_ properties: [String: PropertyValue], seconds: Double, extra: [ComponentInstance] = [], wires: (ComponentInstance) -> [Wire] = { _ in [] }) -> [[String: Double]] {
        let board = part("raspberry_pi_4", "RPI1", x: 0, properties)
        let document = CircuitDocument(components: [board, ground] + extra, wires: [wire(board, "pin6", ground, "gnd")] + wires(board))
        let simulator = CircuitSimulator()
        return (0..<Int((seconds * 100).rounded())).map { _ in
            simulator.step(document: document, dt: 0.01).componentTelemetry[board.id]?.pinVoltages ?? [:]
        }
    }

    private func isHigh(_ samples: [[String: Double]], _ pin: String, at time: Double) -> Bool {
        (samples[Int((time * 100).rounded())][pin] ?? 0) > 2
    }

    @Test func blinkTogglesEveryHalfSecond() {
        let samples = run(["scriptPreset": .string("Blink")], seconds: 3)
        for (time, expected) in [(0.25, true), (0.75, false), (1.25, true), (1.75, false), (2.25, true), (2.75, false)] {
            #expect(isHigh(samples, "gpio17", at: time) == expected, "t = \(time)")
        }
    }

    @Test func trafficLightGoesRedGreenAmber() {
        let samples = run(["scriptPreset": .string("Traffic Light")], seconds: 6)
        func lights(_ time: Double) -> [Bool] {
            ["gpio17", "gpio27", "gpio22"].map { isHigh(samples, $0, at: time) }
        }
        #expect(lights(1) == [true, false, false])
        #expect(lights(3) == [false, false, true])
        #expect(lights(4.3) == [false, true, false])
        #expect(lights(5) == [true, false, false])
    }

    @Test func conditionalScriptFollowsItsInput() {
        let script: [String: PropertyValue] = [
            "script": .string("IF 4 == HIGH THEN HIGH 17\nIF GP4 == LOW THEN LOW 17\nWAIT 10\nLOOP")
        ]
        let released = run(script, seconds: 0.2)
        #expect(!isHigh(released, "gpio17", at: 0.15))

        let button = part("pushbutton", "BTN1", x: 40, ["closed": .bool(true)])
        let pressed = run(script, seconds: 0.2, extra: [button]) { board in
            [wire(board, "pin1", button, "a"), wire(button, "b", board, "gpio4")]
        }
        #expect(isHigh(pressed, "gpio17", at: 0.15))
    }

    @Test func pwmScalesTheOutput() {
        let board = part("raspberry_pi_4", "RPI1", x: 0, ["script": .string("PWM 17 25")])
        let document = CircuitDocument(components: [board, ground], wires: [wire(board, "pin6", ground, "gnd")])
        let simulator = CircuitSimulator()
        // Twenty samples in each 490 Hz period.
        let samples = (0..<400).map { _ in
            simulator.step(document: document, dt: 1.0 / 9_800).componentTelemetry[board.id]?.pinVoltages["gpio17"] ?? 0
        }
        #expect(samples.allSatisfy { abs($0) < 0.01 || abs($0 - 3.3) < 0.01 })
        #expect(abs(samples.reduce(0, +) / 400 - 0.825) < 0.1)
    }

    @Test func unknownPinsAreReported() {
        let board = part("arduino_uno_r3", "ARD1", x: 0, ["script": .string("HIGH D99")])
        let snapshot = CircuitSimulator().solveDC(document: CircuitDocument(components: [board]))
        #expect(snapshot.diagnostics.contains { $0.message.contains("unknown pin D99") })
    }

    @Test(arguments: ["raspberry_pi_4", "raspberry_pi_pico", "arduino_uno_r3", "esp32_devkit"])
    func presetsOnlyUsePinsTheBoardHas(typeID: String) throws {
        let descriptor = try #require(ComponentCatalog().descriptor(for: typeID))
        for preset in BoardScriptPreset.allCases {
            let problems = BoardScriptEngine.problems(in: preset.source(forBoard: typeID), descriptor: descriptor)
            #expect(problems.isEmpty, "\(preset.rawValue): \(problems)")
        }
    }
}

@Suite struct CircuitAnalyzerTests {
    @Test func dcSweepOfADividerIsLinear() {
        let supply = dc("V1", 0, x: 0)
        let top = resistor("R1", 1_000, x: 20)
        let bottom = resistor("R2", 1_000, x: 40)
        let document = CircuitDocument(components: [supply, top, bottom, ground], wires: [
            wire(supply, "pos", top, "a"),
            wire(top, "b", bottom, "a"),
            wire(bottom, "b", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        let points = CircuitAnalyzer.runDCSweep(
            document: document, componentID: supply.id, propertyKey: "voltage",
            start: 0, end: 10, steps: 11, probeComponentID: bottom.id
        )
        #expect(points.count == 11)
        for point in points {
            #expect(abs(point.outputVoltage - point.inputValue / 2) < 1e-3)
            #expect(abs(point.outputCurrent - point.inputValue / 2_000) < 1e-6)
            #expect(abs(point.totalPower - point.inputValue * point.inputValue / 2_000) < 1e-4)
        }
    }

    @Test func lowPassCutoffMatchesTheFormula() throws {
        let document = ExpansionTemplates.makeLowPassFilter()
        let source = try #require(document.components.first { $0.label == "FG1" })
        let probe = try #require(document.components.first { $0.label == "CH2" })
        let result = CircuitAnalyzer.runFrequencySweep(
            document: document, sourceComponentID: source.id, startHz: 1, endHz: 100_000,
            pointsPerDecade: 10, probeComponentID: probe.id
        )
        let expected = 1 / (2 * Double.pi * 1_000 * 0.000_001)
        let cutoff = try #require(result.cutoffHz)
        #expect(abs(cutoff - expected) / expected < 0.005)
        #expect(result.points.count == 51)
        #expect(abs(try #require(result.points.first).gainDB) < 0.01)
        // One pole: close to −90° and −20 dB per decade far above the corner.
        let last = try #require(result.points.last)
        #expect(abs(last.phaseDegrees + 90) < 1)
        #expect(abs(last.gainDB + 56) < 0.5)
    }

    @Test func seriesInductorFormsALowPass() throws {
        let supply = dc("V1", 0, x: 0)
        let coil = part("inductor", "L1", x: 20, ["inductance": .double(0.01), "seriesResistance": .double(0.001)])
        let load = resistor("R1", 100, x: 40)
        let document = CircuitDocument(components: [supply, coil, load, ground], wires: [
            wire(supply, "pos", coil, "a"),
            wire(coil, "b", load, "a"),
            wire(load, "b", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        let result = CircuitAnalyzer.runFrequencySweep(
            document: document, sourceComponentID: supply.id, startHz: 10, endHz: 100_000,
            pointsPerDecade: 10, probeComponentID: load.id
        )
        let expected = 100 / (2 * Double.pi * 0.01)
        #expect(abs(try #require(result.cutoffHz) - expected) / expected < 0.005)
    }

    @Test func truthTableOfAnAndGate() throws {
        let supply = dc("V1", 5, x: 0)
        let a = dc("A", 0, x: 20)
        let b = dc("B", 0, x: 40)
        let gate = part("ic_74hc08", "U1", x: 60)
        let probe = part("logic_probe", "Y", x: 80)
        let document = CircuitDocument(components: [supply, a, b, gate, probe, ground], wires: [
            wire(supply, "pos", gate, "vcc"),
            wire(supply, "neg", gate, "gnd"),
            wire(a, "pos", gate, "1a"),
            wire(a, "neg", supply, "neg"),
            wire(b, "pos", gate, "1b"),
            wire(b, "neg", supply, "neg"),
            wire(gate, "1y", probe, "in"),
            wire(supply, "neg", ground, "gnd")
        ])
        let table = try #require(CircuitAnalyzer.generateTruthTable(
            document: document, inputComponentIDs: [a.id, b.id], outputProbeIDs: [probe.id]
        ))
        #expect(table.inputLabels == ["A", "B"])
        #expect(table.outputLabels == ["Y"])
        #expect(table.rows.map(\.inputs) == [[false, false], [false, true], [true, false], [true, true]])
        #expect(table.rows.map(\.outputs) == [[false], [false], [false], [true]])
    }
}

@Suite struct CircuitLinterTests {
    private func lint(_ components: [ComponentInstance], _ wires: [Wire]) -> [String] {
        let document = CircuitDocument(components: components + [ground], wires: wires)
        let snapshot = CircuitSimulator().solveDC(document: document)
        return CircuitLinter.lint(document: document, snapshot: snapshot).map(\.message)
    }

    @Test func catchesAnUnresistedLED() {
        let supply = dc("V1", 5, x: 0)
        let led = part("led_red", "LED1", x: 20)
        let button = part("switch_spst", "SW1", x: 40, ["closed": .bool(true)])
        let messages = lint([supply, led, button], [
            wire(supply, "pos", button, "a"),
            wire(button, "b", led, "anode"),
            wire(led, "cathode", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        #expect(messages.contains { $0.hasPrefix("LED1") && $0.contains("no current-limiting resistor") })
    }

    @Test func catchesAReversedElectrolyticAndAnOverloadedResistor() {
        let supply = dc("V1", 12, x: 0)
        let load = resistor("R1", 100, x: 20)
        let cap = part("capacitor_electrolytic", "C1", x: 40)
        let messages = lint([supply, load, cap], [
            wire(supply, "pos", load, "a"),
            wire(load, "b", supply, "neg"),
            wire(supply, "pos", cap, "neg"),
            wire(cap, "pos", supply, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        #expect(messages.contains("C1 is reverse polarised."))
        #expect(messages.contains { $0.hasPrefix("R1 dissipates") })
    }

    @Test func catchesDropoutShortsAndFloatingInputs() {
        let supply = dc("V1", 6, x: 0)
        let regulator = part("regulator_lm7805", "REG1", x: 20)
        let shorted = dc("V2", 5, x: 40)
        let gate = part("ic_74hc08", "U1", x: 60)
        let messages = lint([supply, regulator, shorted, gate], [
            wire(supply, "pos", regulator, "in"),
            wire(supply, "neg", regulator, "gnd"),
            wire(shorted, "pos", shorted, "neg"),
            wire(supply, "neg", ground, "gnd")
        ])
        #expect(messages.contains { $0.hasPrefix("REG1 is below dropout") })
        #expect(messages.contains { $0.hasPrefix("V2 is short-circuited") })
        #expect(messages.contains("U1 has floating inputs: 1A, 1B, 2A, 2B, 3A, 3B, 4A, 4B."))
    }

    @Test(arguments: ExpansionTemplates.all.map(\.id))
    func templatesSimulateCleanly(id: String) throws {
        let document = try #require(ExpansionTemplates.all.first { $0.id == id }).build()
        let simulator = CircuitSimulator()
        var snapshot = SimulationSnapshot.empty
        for _ in 0..<120 {
            snapshot = simulator.step(document: document, dt: 1.0 / 60.0)
            #expect(snapshot.isConverged)
        }
        #expect(snapshot.diagnostics.filter { $0.severity != .info }.isEmpty, "\(snapshot.diagnostics.map(\.message))")
        let findings = CircuitLinter.lint(document: document, snapshot: snapshot)
        #expect(findings.isEmpty, "\(findings.map(\.message))")
    }

    @Test func templatesDoWhatTheySay() throws {
        func reading(_ document: CircuitDocument, _ label: String, steps: Int = 30) throws -> ComponentTelemetry {
            let component = try #require(document.components.first { $0.label == label })
            let simulator = CircuitSimulator()
            var snapshot = SimulationSnapshot.empty
            for _ in 0..<steps {
                snapshot = simulator.step(document: document, dt: 1.0 / 60.0)
            }
            return try #require(snapshot.componentTelemetry[component.id])
        }
        #expect(abs(try reading(ExpansionTemplates.makeRegulatedSupply(), "REG1", steps: 600).voltageDrop - 5) < 0.05)
        #expect(abs(try reading(ExpansionTemplates.makeTemperatureSensor(), "VM1").voltageDrop - 0.75) < 0.01)
        #expect(try reading(ExpansionTemplates.makeHBridge(), "M1").isActive)
        #expect(try reading(ExpansionTemplates.makeShiftRegister(), "BAR1", steps: 90).isActive)
    }
}
