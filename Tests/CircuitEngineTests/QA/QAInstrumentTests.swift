import Foundation
import Testing
import CircuitCore
import CircuitEngine

private func sine(amplitude: Double, hertz: Double, offset: Double = 0, rate: Double, count: Int) -> [ProbeSample] {
    (0..<count).map { index in
        let time = Double(index) / rate
        return ProbeSample(time: time, value: offset + amplitude * sin(2 * .pi * hertz * time))
    }
}

/// Builds a trace from a level sequence, one entry per `step` seconds.
private func trace(_ name: String, _ levels: [Bool], step: Double) -> LogicTrace {
    var transitions: [LogicTransition] = []
    var previous: Bool?
    for (index, level) in levels.enumerated() where level != previous {
        let state: LogicState = previous == nil ? (level ? .high : .low) : (level ? .rising : .falling)
        transitions.append(LogicTransition(time: Double(index) * step, state: state))
        previous = level
    }
    return LogicTrace(name: name, transitions: transitions)
}

private struct FixedContext: EquationContext {
    func voltage(net: String) -> Double? {
        ["vout": 3, "vin": 6, "zero": 0][net.lowercased()]
    }

    func current(part: String) -> Double? {
        part.lowercased() == "r1" ? 0.02 : nil
    }

    func power(part: String) -> Double? {
        part.lowercased() == "r1" ? 0.06 : nil
    }
}

@Suite("QA: oscilloscope maths")
struct QAScopeTests {
    @Test(arguments: [(1.0, 10.0, 0.0), (5, 100, 2.5), (0.01, 1_000, -1), (12, 50, 0)])
    func statisticsOfASine(row: (Double, Double, Double)) throws {
        let samples = sine(amplitude: row.0, hertz: row.1, offset: row.2, rate: row.1 * 200, count: 2_000)
        let stats = try #require(OscilloscopeMath.stats(samples))
        #expect(abs(stats.average - row.2) < row.0 * 0.01)
        #expect(qaClose(stats.rms, (row.2 * row.2 + row.0 * row.0 / 2).squareRoot(), within: 0.01))
        #expect(qaClose(stats.peakToPeak, 2 * row.0, within: 0.01))
        #expect(qaClose(try #require(stats.frequencyHz), row.1, within: 0.01))
        #expect(abs(try #require(stats.dutyCycle) - 0.5) < 0.02)
    }

    @Test(arguments: [0.1, 0.25, 0.5, 0.75, 0.9])
    func dutyCycleOfAPulseTrain(duty: Double) throws {
        let samples = (0..<1_000).map { index in
            ProbeSample(time: Double(index) * 1e-4, value: Double(index % 100) < duty * 100 ? 5 : 0)
        }
        let stats = try #require(OscilloscopeMath.stats(samples))
        #expect(abs(try #require(stats.dutyCycle) - duty) < 0.02)
        #expect(qaClose(try #require(stats.frequencyHz), 100, within: 0.01))
    }

    @Test func flatAndEmptySignals() throws {
        #expect(OscilloscopeMath.stats([]) == nil)
        let flat = (0..<100).map { ProbeSample(time: Double($0), value: 3) }
        let stats = try #require(OscilloscopeMath.stats(flat))
        #expect(stats.peakToPeak == 0)
        #expect(stats.frequencyHz == nil)
    }

    @Test func cursorsMeasureTimeAndVoltageDifference() throws {
        let ramp = (0...100).map { ProbeSample(time: Double($0) * 0.01, value: Double($0) * 0.1) }
        let cursors = OscilloscopeMath.cursors(timeA: 0.2, timeB: 0.7, in: ramp)
        #expect(abs(cursors.deltaTime - 0.5) < 1e-9)
        #expect(qaClose(try #require(cursors.inverseDeltaHz), 2, within: 0.001))
        #expect(qaClose(try #require(cursors.deltaValue), 5, within: 0.001))
    }

    @Test func coincidentCursorsHaveNoFrequency() {
        #expect(OscilloscopeMath.cursors(timeA: 1, timeB: 1, in: []).inverseDeltaHz == nil)
    }

    @Test(arguments: [TriggerEdge.rising, TriggerEdge.falling])
    func triggerLocksToTheRequestedEdge(edge: TriggerEdge) {
        let samples = sine(amplitude: 1, hertz: 10, rate: 2_000, count: 2_000)
        let crossings = OscilloscopeMath.crossings(in: samples, level: 0, edge: edge)
        #expect(crossings.count >= 8)
        for time in crossings {
            let slope = cos(2 * .pi * 10 * time)
            #expect(edge == .rising ? slope > 0 : slope < 0)
        }
    }
}

@Suite("QA: logic analyzer decoders")
struct QADecoderTests {
    private func uartLevels(_ bytes: [UInt8], dataBits: Int, parity: UARTParity) -> [Bool] {
        var bits = [Bool](repeating: true, count: 4)
        for byte in bytes {
            let data = (0..<dataBits).map { byte & (1 << $0) != 0 }
            bits.append(false)
            bits.append(contentsOf: data)
            if parity != .none {
                let ones = data.filter { $0 }.count
                bits.append(parity == .even ? ones % 2 == 1 : ones % 2 == 0)
            }
            bits.append(contentsOf: [true, true])
        }
        return bits.flatMap { Array(repeating: $0, count: 8) }
    }

    @Test(arguments: [9_600.0, 19_200, 57_600, 115_200], [UARTParity.none, .even, .odd])
    func uartFramesDecode(baud: Double, parity: UARTParity) {
        let bytes: [UInt8] = [0x00, 0x55, 0xA5, 0xFF, 0x41]
        let line = trace("TX", uartLevels(bytes, dataBits: 8, parity: parity), step: 1 / baud / 8)
        let frames = LogicAnalyzerEngine.decodeUART(line, baudRate: baud, parity: parity)
        #expect(frames.map(\.byte) == bytes)
        #expect(!frames.contains { $0.hasParityError || $0.hasFramingError })
    }

    @Test(arguments: [5, 6, 7, 8])
    func uartShortWords(dataBits: Int) {
        let bytes: [UInt8] = [0x01, 0x15, 0x1F]
        let line = trace("TX", uartLevels(bytes, dataBits: dataBits, parity: .none), step: 1 / 9_600.0 / 8)
        #expect(LogicAnalyzerEngine.decodeUART(line, baudRate: 9_600, dataBits: dataBits).map(\.byte) == bytes)
    }

    @Test func uartWrongParityIsFlagged() {
        let line = trace("TX", uartLevels([0x01], dataBits: 8, parity: .even), step: 1 / 9_600.0 / 8)
        #expect(LogicAnalyzerEngine.decodeUART(line, baudRate: 9_600, parity: .odd).first?.hasParityError == true)
    }

    @Test(arguments: [false, true], [false, true])
    func spiWordsDecodeInEveryMode(cpol: Bool, cpha: Bool) {
        let words: [UInt8] = [0x9F, 0x00, 0x5A]
        var clock = [cpol, cpol]
        var data = [false, false]
        for word in words {
            for bit in (0..<8).reversed() {
                let level = word & (1 << bit) != 0
                // CPHA 0 samples the leading edge, CPHA 1 the trailing edge; data is stable across both.
                clock.append(contentsOf: [cpol, !cpol, !cpol, cpol])
                data.append(contentsOf: [level, level, level, level])
            }
        }
        clock.append(contentsOf: [cpol, cpol])
        data.append(contentsOf: [false, false])
        let decoded = LogicAnalyzerEngine.decodeSPI(clock: trace("SCK", clock, step: 1e-6), mosi: trace("MOSI", data, step: 1e-6), cpol: cpol, cpha: cpha)
        #expect(decoded.map(\.mosi) == words)
    }

    @Test(arguments: [(0x3C, false), (0x50, true), (0x68, false), (0x76, true)])
    func i2cAddressAndDataDecode(row: (Int, Bool)) throws {
        var scl = [true, true]
        var sda = [true, true]
        func push(_ clock: Bool, _ data: Bool) {
            scl.append(clock)
            sda.append(data)
        }
        push(true, false)
        push(false, false)
        for byte in [row.0 << 1 | (row.1 ? 1 : 0), 0xA5] {
            for bit in (0..<8).reversed() {
                let level = byte & (1 << bit) != 0
                push(false, level)
                push(true, level)
                push(false, level)
            }
            push(false, false)
            push(true, false)
            push(false, false)
        }
        push(true, false)
        push(true, true)
        let transaction = try #require(LogicAnalyzerEngine.decodeI2C(scl: trace("SCL", scl, step: 1e-6), sda: trace("SDA", sda, step: 1e-6)).first)
        #expect(transaction.address == row.0)
        #expect(transaction.isRead == row.1)
        #expect(transaction.bytes == [0xA5])
        #expect(transaction.acknowledgements.allSatisfy { $0 })
        #expect(transaction.isStopped)
    }

    @Test(arguments: [(100.0, 0.25), (1_000, 0.5), (490, 0.8)])
    func pwmFrequencyAndDuty(row: (Double, Double)) throws {
        let levels = (0..<500).map { Double($0 % 100) < row.1 * 100 }
        let measured = try #require(LogicAnalyzerEngine.measurePWM(trace("PWM", levels, step: 1 / row.0 / 100)))
        #expect(qaClose(measured.frequencyHz, row.0, within: 0.01))
        #expect(abs(measured.dutyCycle - row.1) < 0.02)
    }

    @Test func decodersSurviveNoiseAndSilence() {
        let silent = LogicTrace(name: "N", transitions: [])
        #expect(LogicAnalyzerEngine.decodeUART(silent, baudRate: 9_600).isEmpty)
        #expect(LogicAnalyzerEngine.decodeSPI(clock: silent, mosi: silent).isEmpty)
        #expect(LogicAnalyzerEngine.decodeI2C(scl: silent, sda: silent).isEmpty)
        #expect(LogicAnalyzerEngine.measurePWM(silent) == nil)
        #expect(LogicAnalyzerEngine.decodeUART(silent, baudRate: 0).isEmpty)
    }

    @Test func capturedClockMatchesTheGenerator() throws {
        var bench = QABench()
        bench.add("clock_generator", "CLK", ["frequencyHz": .double(100), "dutyCycle": .double(0.5)])
        bench.resistor("R1", 10_000)
        bench.ground()
        bench.connect("CLK.out", "R1.a")
        bench.connect("R1.b", "CLK.gnd", "GND1.gnd")
        let channel = LogicChannel(name: "CLK", probe: .pin(componentID: bench.id("CLK"), pinID: "out"))
        let capture = try #require(LogicAnalyzerEngine.capture(document: bench.document, channels: [channel], duration: 0.1, timeStep: 1e-4))
        let measured = try #require(capture.trace(named: "CLK").flatMap(LogicAnalyzerEngine.measurePWM))
        #expect(qaClose(measured.frequencyHz, 100, within: 0.02))
    }

    @Test(arguments: [1, 2, 8, 16])
    func vcdExportFollowsTheStandard(channels: Int) {
        let traces = (0..<channels).map { trace("CH \($0)", [false, true, false, true], step: 1e-3) }
        let text = VCDExporter.export(LogicCapture(traces: traces, duration: 4e-3))
        #expect(text.contains("$timescale 1 ns $end"))
        #expect(text.contains("$enddefinitions $end"))
        let variables = text.split(separator: "\n").filter { $0.hasPrefix("$var wire 1 ") }.map { $0.split(separator: " ") }
        #expect(variables.count == channels)
        #expect(Set(variables.map { $0[3] }).count == channels, "identifier codes collide")
        #expect(variables.allSatisfy { $0.count == 6 }, "a signal name with a space breaks the $var line")
        let times = text.split(separator: "\n").filter { $0.hasPrefix("#") }.compactMap { Int($0.dropFirst()) }
        #expect(times == times.sorted())
        #expect(times.contains(1_000_000))
    }
}

struct QAEquationCase: Sendable {
    let text: String
    let value: Double?

    static let all: [QAEquationCase] = [
        QAEquationCase(text: "1+2*3", value: 7), QAEquationCase(text: "(1+2)*3", value: 9),
        QAEquationCase(text: "10-4-3", value: 3), QAEquationCase(text: "24/4/2", value: 3),
        QAEquationCase(text: "-3+5", value: 2), QAEquationCase(text: "2*-3", value: -6),
        QAEquationCase(text: "V(vout)", value: 3), QAEquationCase(text: "V(vout)/V(vin)", value: 0.5),
        QAEquationCase(text: "I(R1)*1000", value: 20), QAEquationCase(text: "P(R1)", value: 0.06),
        QAEquationCase(text: "db(V(vout)/V(vin))", value: 20 * log10(0.5)), QAEquationCase(text: "sqrt(16)", value: 4),
        QAEquationCase(text: "abs(0-7)", value: 7), QAEquationCase(text: "log10(1000)", value: 3),
        QAEquationCase(text: "ln(1)", value: 0), QAEquationCase(text: "cos(0)", value: 1),
        QAEquationCase(text: "1/0", value: nil), QAEquationCase(text: "1/V(zero)", value: nil),
        QAEquationCase(text: "sqrt(-1)", value: nil), QAEquationCase(text: "ln(0)", value: nil),
        QAEquationCase(text: "V(nowhere)", value: nil), QAEquationCase(text: "I(Q9)", value: nil),
        QAEquationCase(text: "foo(1)", value: nil), QAEquationCase(text: "1+", value: nil),
        QAEquationCase(text: "", value: nil), QAEquationCase(text: "((1)", value: nil),
        QAEquationCase(text: String(repeating: "(", count: 400) + "1", value: nil),
        QAEquationCase(text: String(repeating: "1+", count: 400) + "1", value: nil)
    ]
}

@Suite("QA: equations and probes")
struct QAEquationAndProbeTests {
    @Test(arguments: QAEquationCase.all)
    func expressionEvaluates(row: QAEquationCase) {
        switch EquationEvaluator.evaluate(row.text, context: FixedContext()) {
        case .success(let value):
            #expect(row.value != nil && abs(value - (row.value ?? 0)) < 1e-9, "\(row.text) = \(value)")
        case .failure(let error):
            #expect(row.value == nil, "\(row.text) failed: \(error.message)")
        }
    }

    @Test func probesReadVoltageCurrentPowerAndDifference() throws {
        var bench = QABench()
        bench.supply("V1", 10, ohms: 0.001)
        bench.resistor("R1", 1_000)
        bench.resistor("R2", 3_000)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "R2.a")
        bench.connect("R2.b", "V1.neg", "GND1.gnd")
        let snapshot = bench.solve()
        let top = ProbeNode.endpoint(bench.endpoint("R1.a"))
        let middle = ProbeNode.endpoint(bench.endpoint("R2.a"))
        func value(_ quantity: ProbeQuantity) throws -> Double {
            try #require(quantity.value(in: snapshot, document: bench.document))
        }
        #expect(qaClose(try value(.voltage(middle)), 7.5, within: 0.001))
        #expect(qaClose(try value(.differential(plus: top, minus: middle)), 2.5, within: 0.001))
        #expect(qaClose(try value(.current(componentID: bench.id("R1"))), 0.0025, within: 0.001))
        #expect(qaClose(abs(try value(.power(componentID: bench.id("R2")))), 0.01875, within: 0.001))
        #expect(ProbeQuantity.current(componentID: UUID()).value(in: snapshot, document: bench.document) == nil)
    }

    @Test func snapshotRingKeepsOnlyItsCapacity() {
        var ring = SnapshotRing(capacity: 5)
        let id = UUID()
        for index in 0..<20 {
            ring.append(SimulationSnapshot(time: Double(index), componentTelemetry: [id: ComponentTelemetry(current: Double(index))]))
        }
        let samples = ring.samples(of: .current(componentID: id), document: CircuitDocument())
        #expect(samples.map(\.value) == [15, 16, 17, 18, 19])
    }
}

@Suite("QA: sweeps, Monte Carlo and FFT")
struct QAAnalysisTests {
    private func divider() -> QABench {
        var bench = QABench()
        bench.supply("V1", 10, ohms: 0.001)
        bench.resistor("R1", 1_000)
        bench.resistor("R2", 1_000)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "R2.a")
        bench.connect("R2.b", "V1.neg", "GND1.gnd")
        return bench
    }

    @Test(arguments: [2, 5, 11, 50])
    func dcSweepHasTheRequestedPointsAndValues(steps: Int) {
        let bench = divider()
        let points = CircuitAnalyzer.runDCSweep(document: bench.document, componentID: bench.id("V1"), propertyKey: "voltage", start: 0, end: 10, steps: steps, probeComponentID: bench.id("R2"))
        #expect(points.count == steps)
        for point in points {
            #expect(abs(point.outputVoltage - point.inputValue / 2) < 0.01)
        }
    }

    @Test func parametricSweepMakesOneCurvePerValue() {
        let bench = divider()
        let result = CircuitAnalyzer.runParametricSweep(document: bench.document, componentID: bench.id("R2"), propertyKey: "resistance", values: [500, 1_000, 3_000], analysis: .dc, probe: .component(bench.id("R2")))
        #expect(result.curves.map(\.value) == [500, 1_000, 3_000])
        let outputs = result.curves.compactMap { $0.points.last?.y }
        #expect(outputs.count == 3)
        #expect(outputs == outputs.sorted())
    }

    @Test(arguments: [0.01, 0.05, 0.1])
    func monteCarloStaysInsideTheToleranceEnvelope(tolerance: Double) throws {
        let bench = divider()
        let tolerances = [bench.id("R1"): tolerance, bench.id("R2"): tolerance]
        let result = try #require(CircuitAnalyzer.runMonteCarlo(document: bench.document, trials: 200, probe: .component(bench.id("R2")), tolerances: tolerances))
        #expect(result.samples.count == 200)
        #expect(result.min >= 10 * (1 - tolerance) / 2 - 0.01)
        #expect(result.max <= 10 * (1 + tolerance) / 2 + 0.01)
        #expect(abs(result.mean - 5) < 5 * tolerance / 3)
        #expect(result.stdDev > 0)
        let again = try #require(CircuitAnalyzer.runMonteCarlo(document: bench.document, trials: 200, probe: .component(bench.id("R2")), tolerances: tolerances))
        #expect(again.samples == result.samples, "the same seed must repeat")
    }

    @Test(arguments: [(50.0, 1.0), (120, 3.3), (440, 0.5), (1_000, 5), (3_300, 2)])
    func fftFindsThePeak(row: (Double, Double)) throws {
        let id = UUID()
        let history = sine(amplitude: row.1, hertz: row.0, rate: 20_000, count: 4_096).map { OscilloscopeSample(time: $0.time, values: [id: $0.value]) }
        let spectrum = try #require(SpectrumAnalyzer.analyze(history: history, probeID: id))
        #expect(qaClose(spectrum.fundamentalHz, row.0, within: 0.01), "peak at \(spectrum.fundamentalHz) Hz")
        #expect(spectrum.thdPercent < 1)
        let strongest = try #require(spectrum.bins.dropFirst().map(\.amplitudeV).max())
        #expect(strongest > row.1 * 0.8 && strongest < row.1 * 1.05)
    }

    @Test func squareWaveHasTheExpectedDistortion() throws {
        let id = UUID()
        let history = (0..<4_096).map { index in
            OscilloscopeSample(time: Double(index) / 25_600, values: [id: index % 256 < 128 ? 1.0 : -1.0])
        }
        let spectrum = try #require(SpectrumAnalyzer.analyze(history: history, probeID: id))
        #expect(spectrum.thdPercent > 40 && spectrum.thdPercent < 50)
    }
}

@Suite("QA: SPICE subcircuits, models and parameters")
struct QASPICETests {
    private func dividerNetlist(_ body: String) -> String {
        "* qa\nV1 in 0 10\n\(body)\n.end\n"
    }

    private func voltageAcross(_ label: String, _ result: SPICECircuitResult) throws -> Double {
        let part = try #require(result.document.components.first { $0.label == label || $0.label.hasSuffix(label) }, "\(result.diagnostics)")
        let snapshot = CircuitSimulator().solveDC(document: result.document)
        return abs(snapshot.componentTelemetry[part.id]?.voltageDrop ?? .nan)
    }

    @Test func subcircuitInstanceBehavesLikeItsContents() {
        let text = dividerNetlist(".subckt half a b\nR1 a b 1k\nR2 b 0 1k\n.ends\nX1 in mid half\nRL mid 0 1meg")
        let result = SPICESubcircuitEngine.importNetlist(text)
        #expect(!result.hasErrors, "\(result.diagnostics)")
        #expect(CircuitSimulator().solveDC(document: result.document).isConverged)
    }

    @Test func nestedSubcircuitsExpand() {
        let text = dividerNetlist(".subckt unit a b\nR1 a b 1k\n.ends\n.subckt pair a b\nX1 a m unit\nX2 m b unit\n.ends\nX9 in 0 pair")
        let result = SPICESubcircuitEngine.importNetlist(text)
        #expect(!result.hasErrors, "\(result.diagnostics)")
        let snapshot = CircuitSimulator().solveDC(document: result.document)
        #expect(snapshot.componentTelemetry.values.contains { qaClose(abs($0.current), 0.005, within: 0.02) })
    }

    @Test(arguments: [("{r}", ".param r=2k"), ("{2*r}", ".param r=1k"), ("{base+base}", ".param base=1k")])
    func parametersResolveInValues(row: (String, String)) throws {
        let result = SPICESubcircuitEngine.importNetlist(dividerNetlist("\(row.1)\nR1 in mid \(row.0)\nR2 mid 0 2k"))
        #expect(!result.hasErrors, "\(result.diagnostics)")
        #expect(qaClose(try voltageAcross("R2", result), 5, within: 0.01))
    }

    @Test(arguments: [
        "X1 in 0 missing",
        ".subckt loop a b\nX1 a b loop\n.ends\nX2 in 0 loop",
        ".subckt a p q\nX1 p q b\n.ends\n.subckt b p q\nX1 p q a\n.ends\nX9 in 0 a",
        ".subckt two a b\nR1 a b 1k\n.ends\nX1 in two",
        "R1 in 0 {undefined_value}",
        "R1 in 0"
    ])
    func brokenNetlistReportsAnError(body: String) {
        let result = SPICESubcircuitEngine.importNetlist(dividerNetlist(body))
        #expect(result.hasErrors, "accepted without an error: \(body) \(result.diagnostics)")
    }

    @Test func importedPartsHaveUniqueIDs() {
        let text = dividerNetlist(".subckt unit a b\nR1 a b 1k\n.ends\nX1 in m unit\nX2 m 0 unit\nX3 in 0 unit")
        let result = SPICESubcircuitEngine.importNetlist(text)
        let ids = result.document.components.map(\.id) + result.document.subcircuits.flatMap { $0.components.map(\.id) }
        #expect(Set(ids).count == ids.count)
    }

    @Test(arguments: ["", "\n\n", "garbage line here", ".subckt open a b\nR1 a b 1k", ".model", "R1", String(repeating: "R1 a b 1k\n", count: 2_000)])
    func hostileInputNeverCrashes(text: String) {
        _ = SPICESubcircuitEngine.importNetlist(text)
        _ = SPICEImporter.importNetlist(text)
    }

    @Test func diodeModelParametersChangeTheForwardDrop() throws {
        var drops: [Double] = []
        for saturation in ["1e-14", "1e-6"] {
            let result = SPICESubcircuitEngine.importNetlist(dividerNetlist(".model dm D(IS=\(saturation) N=1)\nR1 in a 1k\nD1 a 0 dm"))
            drops.append(try voltageAcross("D1", result))
        }
        #expect(drops[0] > drops[1] + 0.2, "drops \(drops)")
    }
}
