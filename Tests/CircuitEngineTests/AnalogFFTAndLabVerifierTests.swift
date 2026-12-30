import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

private func part(_ type: String, _ label: String, _ x: Int, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
    ComponentInstance(typeID: type, label: label, position: GridPoint(x: x * 20, y: 40), properties: properties)
}

private func wire(_ a: ComponentInstance, _ aPin: String, _ b: ComponentInstance, _ bPin: String) -> Wire {
    Wire(start: .componentPin(componentID: a.id, pinID: aPin), end: .componentPin(componentID: b.id, pinID: bPin))
}

private func dc(_ label: String, _ volts: Double, _ x: Int) -> ComponentInstance {
    part("dc_voltage_source", label, x, ["voltage": .double(volts), "internalResistance": .double(0.001)])
}

private func resistor(_ label: String, _ ohms: Double, _ x: Int) -> ComponentInstance {
    part("resistor", label, x, ["resistance": .double(ohms), "powerRating": .double(1)])
}

private func pinVoltage(_ snapshot: SimulationSnapshot, _ component: ComponentInstance, _ pin: String) -> Double {
    snapshot.componentTelemetry[component.id]?.pinVoltages[pin] ?? .nan
}

/// A chip powered from 5 V with extra parts around it.
private struct Bench {
    let supply = dc("VCC", 5, 1)
    let ground = part("ground", "GND1", 2)
    var chip: ComponentInstance
    var components: [ComponentInstance] = []
    var wires: [Wire] = []
    let simulator = CircuitSimulator()

    init(_ type: String) {
        chip = part(type, "U1", 0)
        wires = [wire(supply, "pos", chip, "vcc"), wire(supply, "neg", chip, "gnd"), wire(supply, "neg", ground, "gnd")]
    }

    var document: CircuitDocument {
        CircuitDocument(components: [chip, supply, ground] + components, wires: wires)
    }

    /// Drives a chip pin from its own adjustable source.
    mutating func drive(_ pin: String, _ volts: Double) {
        if let index = components.firstIndex(where: { $0.label == pin }) {
            components[index].properties["voltage"] = .double(volts)
            return
        }
        let source = dc(pin, volts, 10 + components.count)
        components.append(source)
        wires += [wire(source, "pos", chip, pin), wire(source, "neg", supply, "neg")]
    }

    func step() -> SimulationSnapshot {
        simulator.step(document: document, dt: 0.01)
    }
}

@Suite struct AnalogCommSimulationTests {
    @Test func registryHasEveryModel() {
        let registry = SimulationStampRegistry()
        for descriptor in AnalogCommPack().descriptors {
            #expect(registry.model(for: descriptor.simulationModelID) != nil, "\(descriptor.typeID)")
        }
    }

    @Test func decadeCounterStepsThroughTheTenOutputs() {
        var bench = Bench("ic_cd4017")
        func high(_ snapshot: SimulationSnapshot) -> [Int] {
            (0...9).filter { pinVoltage(snapshot, bench.chip, "q\($0)") > 2.5 }
        }
        bench.drive("clk", 0)
        bench.drive("rst", 0)
        bench.drive("en", 0)
        #expect(high(bench.step()) == [0])
        for expected in (1...10).map({ $0 % 10 }) {
            bench.drive("clk", 5)
            let snapshot = bench.step()
            #expect(high(snapshot) == [expected])
            #expect((pinVoltage(snapshot, bench.chip, "co") > 2.5) == (expected < 5))
            bench.drive("clk", 0)
            _ = bench.step()
        }
        // EN high inhibits the clock and RST returns to Q0.
        bench.drive("clk", 5)
        _ = bench.step()
        bench.drive("clk", 0)
        bench.drive("en", 5)
        _ = bench.step()
        bench.drive("clk", 5)
        #expect(high(bench.step()) == [1])
        bench.drive("rst", 5)
        #expect(high(bench.step()) == [0])
    }

    @Test func schmittInverterHasHysteresis() {
        var bench = Bench("ic_74hc14")
        func output(_ volts: Double) -> Bool {
            bench.drive("1a", volts)
            return pinVoltage(bench.step(), bench.chip, "1y") > 2.5
        }
        #expect(output(0))
        #expect(output(2.2))
        #expect(!output(3.2))
        #expect(!output(2.2))
        #expect(output(1.2))
        #expect(output(2.2))
    }

    @Test func dualOpAmpChannelsAreIndependent() {
        var bench = Bench("ic_lm358")
        // Channel 1 is a follower, channel 2 a comparator.
        bench.drive("1pos", 2)
        bench.wires.append(wire(bench.chip, "1out", bench.chip, "1neg"))
        bench.drive("2pos", 3)
        bench.drive("2neg", 1)
        var snapshot = bench.step()
        #expect(abs(pinVoltage(snapshot, bench.chip, "1out") - 2) < 0.02)
        #expect(abs(pinVoltage(snapshot, bench.chip, "2out") - 3.5) < 0.05)
        bench.drive("2pos", 0)
        snapshot = bench.step()
        #expect(pinVoltage(snapshot, bench.chip, "2out") < 0.05)
    }

    @Test func comparatorOutputsAreOpenCollector() {
        var bench = Bench("ic_lm339")
        let pullUp = resistor("R1", 10_000, 5)
        bench.components.append(pullUp)
        bench.wires += [wire(pullUp, "a", bench.supply, "pos"), wire(pullUp, "b", bench.chip, "1out")]
        bench.drive("1pos", 3)
        bench.drive("1neg", 1)
        #expect(pinVoltage(bench.step(), bench.chip, "1out") > 4.9)
        bench.drive("1pos", 0)
        #expect(pinVoltage(bench.step(), bench.chip, "1out") < 0.1)
    }

    @Test func audioAmplifierBiasesAndAmplifies() {
        var bench = Bench("ic_lm386")
        bench.drive("inNeg", 0)
        bench.drive("inPos", 0)
        #expect(abs(pinVoltage(bench.step(), bench.chip, "out") - 2.5) < 0.05)
        bench.drive("inPos", 0.05)
        #expect(abs(pinVoltage(bench.step(), bench.chip, "out") - 3.5) < 0.05)
        bench.drive("inPos", 1)
        #expect(abs(pinVoltage(bench.step(), bench.chip, "out") - 4) < 0.05)
    }

    @Test(arguments: [8.0, -8.0])
    func bridgeRectifiesBothPolarities(volts: Double) throws {
        let source = dc("V1", volts, 0)
        let bridge = part("bridge_rectifier_db107", "BR1", 1)
        let load = resistor("R1", 1_000, 2)
        let ground = part("ground", "GND1", 3)
        let document = CircuitDocument(components: [source, bridge, load, ground], wires: [
            wire(source, "pos", bridge, "ac1"), wire(source, "neg", bridge, "ac2"),
            wire(bridge, "pos", load, "a"), wire(load, "b", bridge, "neg"), wire(bridge, "neg", ground, "gnd")
        ])
        let snapshot = CircuitSimulator().solveDC(document: document)
        let reading = try #require(snapshot.componentTelemetry[load.id])
        #expect(snapshot.isConverged)
        #expect(reading.voltageDrop > 6 && reading.voltageDrop < 6.8)
    }

    @Test func transformerFollowsItsTurnsRatio() throws {
        let source = part("function_generator", "FG1", 0, ["frequency": .double(50), "amplitude": .double(10)])
        let transformer = part("transformer_ac", "T1", 1, ["primaryTurns": .double(1000), "secondaryTurns": .double(200), "windingResistance": .double(0.01)])
        let load = resistor("R1", 100, 2)
        let ground = part("ground", "GND1", 3)
        let document = CircuitDocument(components: [source, transformer, load, ground], wires: [
            wire(source, "pos", transformer, "p1"), wire(source, "neg", transformer, "p2"),
            wire(source, "neg", ground, "gnd"),
            wire(transformer, "s1", load, "a"), wire(transformer, "s2", load, "b")
        ])
        let simulator = CircuitSimulator()
        var peak = 0.0
        for step in 0..<200 {
            let snapshot = simulator.step(document: document, dt: 0.001)
            if step >= 160 {
                peak = max(peak, abs(try #require(snapshot.componentTelemetry[load.id]).voltageDrop))
            }
        }
        #expect(abs(peak - 2) < 0.05, "peak = \(peak)")
    }

    @Test func solidStateRelaySwitchesItsLoad() {
        let control = dc("V1", 0, 0)
        let relay = part("relay_ssr", "SSR1", 1)
        let supply = dc("V2", 12, 2)
        let load = resistor("R1", 1_000, 3)
        let ground = part("ground", "GND1", 4)
        var document = CircuitDocument(components: [control, relay, supply, load, ground], wires: [
            wire(control, "pos", relay, "inPos"), wire(control, "neg", relay, "inNeg"),
            wire(supply, "pos", load, "a"), wire(load, "b", relay, "load1"),
            wire(relay, "load2", supply, "neg"), wire(supply, "neg", ground, "gnd")
        ])
        let simulator = CircuitSimulator()
        #expect(abs(simulator.step(document: document).componentTelemetry[load.id]!.current) < 0.000_1)
        document.components[0].properties["voltage"] = .double(5)
        #expect(simulator.step(document: document).componentTelemetry[load.id]!.current > 0.011)
    }

    @Test func fourDigitDisplayShowsTheInputVoltage() {
        let source = dc("V1", 3.3, 0)
        let display = part("seven_segment_4digit", "DISP1", 1)
        let ground = part("ground", "GND1", 3)
        let document = CircuitDocument(components: [source, display, ground], wires: [
            wire(source, "pos", display, "in"), wire(source, "neg", display, "gnd"), wire(source, "neg", ground, "gnd")
        ])
        let lit = CircuitSimulator().step(document: document).componentTelemetry[display.id]!.segmentBrightness
        func digit(_ n: Int) -> String {
            ["a", "b", "c", "d", "e", "f", "g"].filter { lit["\(n)\($0)"] != nil }.joined()
        }
        #expect((1...4).map(digit) == ["abcdg", "abcdg", "abcdef", "abcdef"])
        #expect(lit["1dp"] != nil)
    }

    @Test func fourDigitDisplayMultiplexesAndHoldsBriefly() {
        let high = dc("VH", 3, 0)
        let display = part("seven_segment_4digit", "DISP1", 1)
        let ground = part("ground", "GND1", 3)
        let series = resistor("R1", 220, 4)
        var document = CircuitDocument(components: [high, display, ground, series], wires: [
            wire(high, "pos", series, "a"), wire(series, "b", display, "b"),
            wire(high, "neg", ground, "gnd"), wire(display, "d2", ground, "gnd")
        ])
        let simulator = CircuitSimulator()
        func lit() -> [String] {
            simulator.step(document: document, dt: 0.02).componentTelemetry[display.id]!.segmentBrightness.keys.sorted()
        }
        #expect(lit() == ["2b"])
        document.components[0].properties["voltage"] = .double(0)
        #expect(lit() == ["2b"])
        _ = lit()
        #expect(lit().isEmpty)
    }

    @Test func microphoneSwingsAroundHalfSupply() {
        var bench = Bench("microphone_electret")
        bench.chip.properties = ["soundLevel": .double(1), "frequencyHz": .double(5)]
        var values: [Double] = []
        for _ in 0..<40 {
            values.append(pinVoltage(bench.step(), bench.chip, "out"))
        }
        #expect(values.max()! > 3.3 && values.min()! < 1.7)
    }
}

@Suite struct SPICERoundTripTests {
    @Test func exportedCircuitImportsToTheSameVoltages() throws {
        let supply = dc("V1", 9, 0)
        let top = resistor("R1", 4_700, 1)
        let bottom = resistor("R2", 2_200, 2)
        let series = resistor("R3", 330, 3)
        let led = part("led_red", "LED1", 4)
        let drive = resistor("R4", 22_000, 5)
        let load = resistor("R5", 470, 6)
        let transistor = part("npn_bjt", "Q1", 7)
        let diode = part("diode", "D1", 8)
        let coil = part("inductor", "L1", 9)
        let gate = resistor("R6", 100, 10)
        let mosfet = part("n_mosfet", "M1", 11)
        let cap = part("capacitor_ceramic", "C1", 12)
        let ground = part("ground", "GND1", 13)
        let original = CircuitDocument(
            components: [supply, top, bottom, series, led, drive, load, transistor, diode, coil, gate, mosfet, cap, ground],
            wires: [
                wire(supply, "neg", ground, "gnd"),
                wire(supply, "pos", top, "a"), wire(top, "b", bottom, "a"), wire(bottom, "b", ground, "gnd"),
                wire(top, "b", cap, "a"), wire(cap, "b", ground, "gnd"),
                wire(supply, "pos", series, "a"), wire(series, "b", led, "anode"), wire(led, "cathode", ground, "gnd"),
                wire(supply, "pos", drive, "a"), wire(drive, "b", transistor, "base"),
                wire(supply, "pos", load, "a"), wire(load, "b", transistor, "collector"), wire(transistor, "emitter", ground, "gnd"),
                wire(supply, "pos", coil, "a"), wire(coil, "b", diode, "anode"), wire(diode, "cathode", gate, "a"),
                wire(gate, "b", mosfet, "drain"), wire(mosfet, "gate", top, "b"), wire(mosfet, "source", ground, "gnd")
            ]
        )

        let netlist = SPICEExporter.export(document: original)
        let imported = SPICEImporter.importNetlist(netlist)
        #expect(imported.warnings.isEmpty, "\(imported.warnings)\n\(netlist)")

        let before = CircuitSimulator().solveDC(document: original)
        let after = CircuitSimulator().solveDC(document: imported.document)
        func voltage(_ snapshot: SimulationSnapshot, _ document: CircuitDocument, _ label: String, _ pin: String) throws -> Double {
            let component = try #require(document.components.first { $0.label == label }, "\(label)")
            return pinVoltage(snapshot, component, pin)
        }
        // (original label, pin, imported label): the exporter prefixes names with the element letter.
        let points = [
            ("R1", "b", "R1"), ("LED1", "anode", "DLED1"), ("Q1", "base", "Q1"),
            ("Q1", "collector", "Q1"), ("D1", "anode", "D1"), ("M1", "drain", "M1")
        ]
        for (label, pin, importedLabel) in points {
            let expected = try voltage(before, original, label, pin)
            let actual = try voltage(after, imported.document, importedLabel, pin)
            #expect(abs(expected - actual) < 0.01, "\(label).\(pin): \(expected) vs \(actual)")
        }
    }
}

private func samples(frequency: Double, rate: Double, count: Int, probe: UUID, square: Bool = false) -> [OscilloscopeSample] {
    (0..<count).map { index in
        let time = Double(index) / rate
        let sine = sin(2 * .pi * frequency * time + 0.01)
        return OscilloscopeSample(time: time, values: [probe: square ? (sine >= 0 ? 1 : -1) : 2.5 + sine])
    }
}

@Suite struct SpectrumAnalyzerTests {
    @Test(arguments: [(10.0, 640.0), (50.0, 1_000.0), (50.0, 3_200.0)])
    func findsTheSineFundamental(frequency: Double, rate: Double) throws {
        let probe = UUID()
        let result = try #require(SpectrumAnalyzer.analyze(history: samples(frequency: frequency, rate: rate, count: 400, probe: probe), probeID: probe))
        #expect(result.bins.count == 129)
        #expect(abs(result.fundamentalHz - frequency) < frequency * 0.02)
        #expect(result.thdPercent < 2)
        #expect(abs(result.bins[0].amplitudeV - 2.5) < 0.1)
    }

    @Test func squareWaveHasOddHarmonics() throws {
        let probe = UUID()
        let history = samples(frequency: 10, rate: 640, count: 256, probe: probe, square: true)
        let result = try #require(SpectrumAnalyzer.analyze(history: history, probeID: probe))
        #expect(abs(result.fundamentalHz - 10) < 0.2)
        // Bins are 2.5 Hz apart.
        let first = result.bins[4].amplitudeV
        #expect(abs(first - 4 / .pi) < 0.02)
        #expect(abs(result.bins[12].amplitudeV - first / 3) < 0.03)
        #expect(result.bins[8].amplitudeV < 0.05)
        #expect(result.thdPercent > 40 && result.thdPercent < 50)
    }

    @Test func worksOnSimulatedHistory() throws {
        let generator = part("function_generator", "FG1", 0, ["frequency": .double(10), "amplitude": .double(1)])
        let probe = part("oscilloscope_probe", "CH1", 1)
        let ground = part("ground", "GND1", 2)
        let document = CircuitDocument(components: [generator, probe, ground], wires: [
            wire(generator, "pos", probe, "probe"), wire(generator, "neg", ground, "gnd")
        ])
        let simulator = CircuitSimulator()
        var snapshot = SimulationSnapshot.empty
        for _ in 0..<300 {
            snapshot = simulator.step(document: document, dt: 1.0 / 640)
        }
        let result = try #require(SpectrumAnalyzer.analyze(history: snapshot.oscilloscopeHistory, probeID: probe.id))
        #expect(abs(result.fundamentalHz - 10) < 0.2)
    }

    @Test func needsEnoughSamplesAndReportsSilence() throws {
        let probe = UUID()
        #expect(SpectrumAnalyzer.analyze(history: samples(frequency: 1, rate: 10, count: 7, probe: probe), probeID: probe) == nil)
        #expect(SpectrumAnalyzer.analyze(history: [], probeID: probe) == nil)
        let flat = (0..<16).map { OscilloscopeSample(time: Double($0), values: [probe: 3]) }
        let result = try #require(SpectrumAnalyzer.analyze(history: flat, probeID: probe))
        #expect(result.fundamentalHz == 0 && result.thdPercent == 0)
    }
}

// MARK: - Labs

/// Builds a solution on top of a lab's starter parts.
private struct Solution {
    var document: CircuitDocument

    init(_ lab: CircuitLab) {
        document = lab.starterDocument
    }

    subscript(_ label: String) -> ComponentInstance {
        document.components.first { $0.label == label }!
    }

    @discardableResult
    mutating func add(_ type: String, _ label: String, _ properties: [String: PropertyValue] = [:]) -> ComponentInstance {
        let component = part(type, label, 10 + document.components.count, properties)
        document.components.append(component)
        return component
    }

    mutating func join(_ a: String, _ aPin: String, _ b: String, _ bPin: String) {
        document.wires.append(wire(self[a], aPin, self[b], bPin))
    }
}

private func grade(_ lab: CircuitLab, _ document: CircuitDocument) -> LabReport {
    let snapshot = CircuitSimulator().step(document: document)
    return LabVerifier.evaluate(lab: lab, document: document, snapshot: snapshot)
}

private func expectComplete(_ lab: CircuitLab, _ document: CircuitDocument) {
    let report = grade(lab, document)
    let failed = report.results.filter { !$0.passed }.map { "\($0.objective.id): \($0.measuredText)" }
    #expect(report.isComplete, "\(lab.id) \(failed)")
    #expect(report.completionPercent == 100)
}

private func failedIDs(_ lab: CircuitLab, _ document: CircuitDocument) -> Set<String> {
    Set(grade(lab, document).results.filter { !$0.passed }.map(\.objective.id))
}

private func lab(_ id: String) -> CircuitLab {
    CircuitLabs.lab(id: id)!
}

@Suite struct LabVerifierTests {
    @Test func noStarterIsAlreadyComplete() {
        for lab in CircuitLabs.all {
            #expect(!grade(lab, lab.starterDocument).isComplete, "\(lab.id)")
        }
    }

    private func ledSolution(_ ohms: Double) -> CircuitDocument {
        var s = Solution(lab("safe_led_current"))
        s.add("resistor", "R1", ["resistance": .double(ohms)])
        s.join("BAT1", "pos", "R1", "a")
        s.join("R1", "b", "LED1", "anode")
        s.join("LED1", "cathode", "BAT1", "neg")
        s.join("BAT1", "neg", "GND1", "gnd")
        return s.document
    }

    @Test func safeLED() {
        expectComplete(lab("safe_led_current"), ledSolution(470))
        #expect(failedIDs(lab("safe_led_current"), ledSolution(10_000)).contains("current"))
        #expect(failedIDs(lab("safe_led_current"), ledSolution(100)).contains("current"))
    }

    private func dividerSolution(_ top: Double, _ bottom: Double) -> CircuitDocument {
        var s = Solution(lab("voltage_divider"))
        s.add("resistor", "R1", ["resistance": .double(top)])
        s.add("resistor", "R2", ["resistance": .double(bottom)])
        s.join("V1", "pos", "R1", "a")
        s.join("R1", "b", "R2", "a")
        s.join("R2", "b", "V1", "neg")
        s.join("V1", "neg", "GND1", "gnd")
        s.join("VOUT", "pos", "R1", "b")
        s.join("VOUT", "neg", "V1", "neg")
        return s.document
    }

    @Test func voltageDivider() {
        expectComplete(lab("voltage_divider"), dividerSolution(4_700, 2_700))
        #expect(failedIDs(lab("voltage_divider"), dividerSolution(1_000, 1_000)) == ["output"])
    }

    private func regulatorSolution(load: Double?) -> CircuitDocument {
        var s = Solution(lab("regulated_5v"))
        s.join("BAT1", "pos", "REG1", "in")
        s.join("BAT1", "neg", "REG1", "gnd")
        s.join("BAT1", "neg", "GND1", "gnd")
        s.join("REG1", "out", "VOUT", "pos")
        s.join("VOUT", "neg", "GND1", "gnd")
        if let load {
            s.add("resistor", "RL", ["resistance": .double(load), "powerRating": .double(0.5)])
            s.join("REG1", "out", "RL", "a")
            s.join("RL", "b", "GND1", "gnd")
        }
        return s.document
    }

    @Test func regulatedSupply() {
        expectComplete(lab("regulated_5v"), regulatorSolution(load: 220))
        #expect(failedIDs(lab("regulated_5v"), regulatorSolution(load: nil)) == ["load"])
    }

    private func switchSolution(base: Double) -> CircuitDocument {
        var s = Solution(lab("npn_switch"))
        s.add("resistor", "RB", ["resistance": .double(base)])
        s.add("resistor", "RL", ["resistance": .double(270)])
        s.join("V1", "pos", "SW1", "a")
        s.join("SW1", "b", "RB", "a")
        s.join("RB", "b", "Q1", "base")
        s.join("V1", "pos", "RL", "a")
        s.join("RL", "b", "Q1", "collector")
        s.join("Q1", "emitter", "V1", "neg")
        s.join("V1", "neg", "GND1", "gnd")
        return s.document
    }

    @Test func transistorSwitch() {
        expectComplete(lab("npn_switch"), switchSolution(base: 10_000))
        #expect(failedIDs(lab("npn_switch"), switchSolution(base: 1_000)).contains("base"))
        #expect(failedIDs(lab("npn_switch"), switchSolution(base: 1_000_000)).contains("saturated"))
    }

    private func filterSolution(_ ohms: Double) -> CircuitDocument {
        var s = Solution(lab("rc_low_pass"))
        s.add("resistor", "R1", ["resistance": .double(ohms)])
        s.add("capacitor_ceramic", "C1", ["capacitance": .double(100e-9)])
        s.join("FG1", "pos", "R1", "a")
        s.join("R1", "b", "C1", "a")
        s.join("C1", "b", "FG1", "neg")
        s.join("FG1", "neg", "GND1", "gnd")
        s.join("VOUT", "pos", "R1", "b")
        s.join("VOUT", "neg", "GND1", "gnd")
        return s.document
    }

    @Test func lowPassFilter() {
        expectComplete(lab("rc_low_pass"), filterSolution(2_200))
        #expect(failedIDs(lab("rc_low_pass"), filterSolution(10_000)) == ["cutoff"])
    }

    private func gateSolution(pullDowns: Bool) -> CircuitDocument {
        var s = Solution(lab("logic_and"))
        s.join("V1", "pos", "U1", "vcc")
        s.join("V1", "neg", "U1", "gnd")
        s.join("V1", "neg", "GND1", "gnd")
        for (name, pin, label) in [("SW_A", "1a", "RA"), ("SW_B", "1b", "RB")] {
            s.join("V1", "pos", name, "a")
            s.join(name, "b", "U1", pin)
            if pullDowns {
                s.add("resistor", label, ["resistance": .double(10_000)])
                s.join("U1", pin, label, "a")
                s.join(label, "b", "GND1", "gnd")
            }
        }
        s.join("U1", "1y", "Y", "in")
        return s.document
    }

    @Test func andGate() {
        expectComplete(lab("logic_and"), gateSolution(pullDowns: true))
        #expect(failedIDs(lab("logic_and"), gateSolution(pullDowns: false)) == ["table"])
    }

    private func chaserSolution(leds: Int, ohms: Double) -> CircuitDocument {
        var s = Solution(lab("cd4017_chaser"))
        s.join("V1", "pos", "U1", "vcc")
        s.join("V1", "neg", "U1", "gnd")
        s.join("V1", "neg", "GND1", "gnd")
        s.join("CLK1", "out", "U1", "clk")
        s.join("CLK1", "gnd", "GND1", "gnd")
        s.join("U1", "en", "GND1", "gnd")
        s.join("U1", "rst", "GND1", "gnd")
        s.add("resistor", "R1", ["resistance": .double(ohms)])
        s.join("R1", "b", "GND1", "gnd")
        for index in 0..<leds {
            s.add("led_red", "LED\(index)")
            s.join("U1", "q\(index)", "LED\(index)", "anode")
            s.join("LED\(index)", "cathode", "R1", "a")
        }
        return s.document
    }

    @Test func ledChaser() {
        expectComplete(lab("cd4017_chaser"), chaserSolution(leds: 4, ohms: 330))
        #expect(failedIDs(lab("cd4017_chaser"), chaserSolution(leds: 3, ohms: 330)) == ["sequence"])
        #expect(failedIDs(lab("cd4017_chaser"), chaserSolution(leds: 4, ohms: 1)).contains("protected"))
    }

    private func rectifierSolution(capacitance: Double?) -> CircuitDocument {
        var s = Solution(lab("bridge_rectifier"))
        s.add("resistor", "RL", ["resistance": .double(1_000)])
        s.join("FG1", "pos", "BR1", "ac1")
        s.join("FG1", "neg", "BR1", "ac2")
        s.join("BR1", "pos", "RL", "a")
        s.join("RL", "b", "BR1", "neg")
        s.join("BR1", "neg", "GND1", "gnd")
        s.join("VOUT", "pos", "BR1", "pos")
        s.join("VOUT", "neg", "BR1", "neg")
        if let capacitance {
            s.add("capacitor_electrolytic", "C1", ["capacitance": .double(capacitance)])
            s.join("BR1", "pos", "C1", "pos")
            s.join("C1", "neg", "BR1", "neg")
        }
        return s.document
    }

    @Test func rectifier() {
        expectComplete(lab("bridge_rectifier"), rectifierSolution(capacitance: 470e-6))
        let unsmoothed = failedIDs(lab("bridge_rectifier"), rectifierSolution(capacitance: nil))
        #expect(unsmoothed.contains("ripple"))
        #expect(!unsmoothed.contains("bridge"))
    }

    @Test func partialCompletionIsReported() {
        let report = grade(lab("voltage_divider"), dividerSolution(1_000, 1_000))
        #expect(abs(report.completionPercent - 200.0 / 3) < 0.01)
        #expect(!report.isComplete)
    }
}
