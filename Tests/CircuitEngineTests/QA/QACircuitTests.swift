import Foundation
import Testing
import CircuitCore
import CircuitEngine

/// A four-diode bridge fed by a floating sine source, with a load and an optional filter capacitor.
private func bridge(peak: Double, hertz: Double, load: Double, capacitance: Double?) -> QABench {
    var bench = QABench()
    bench.add("function_generator", "AC", ["amplitude": .double(peak), "frequency": .double(hertz)])
    for label in ["D1", "D2", "D3", "D4"] {
        bench.add("diode", label)
    }
    bench.resistor("RL", load)
    bench.ground()
    bench.connect("AC.pos", "D1.anode", "D3.cathode")
    bench.connect("AC.neg", "D2.anode", "D4.cathode")
    bench.connect("D1.cathode", "D2.cathode", "RL.a")
    bench.connect("D3.anode", "D4.anode", "RL.b", "GND1.gnd")
    if let capacitance {
        bench.add("capacitor_electrolytic", "C1", ["capacitance": .double(capacitance)])
        bench.connect("C1.pos", "RL.a")
        bench.connect("C1.neg", "GND1.gnd")
    }
    return bench
}

private func rcLowPass(ohms: Double, farads: Double) -> QABench {
    var bench = QABench()
    bench.add("function_generator", "IN", ["amplitude": .double(1), "frequency": .double(100)])
    bench.resistor("R1", ohms)
    bench.add("capacitor_ceramic", "C1", ["capacitance": .double(farads)])
    bench.ground()
    bench.connect("IN.pos", "R1.a")
    bench.connect("R1.b", "C1.a")
    bench.connect("C1.b", "IN.neg", "GND1.gnd")
    return bench
}

/// 555 in the classic astable wiring.
private func astable(r1: Double, r2: Double, farads: Double) -> QABench {
    var bench = QABench()
    bench.supply("V1", 5)
    bench.add("timer_555", "U1")
    bench.resistor("R1", r1)
    bench.resistor("R2", r2)
    bench.add("capacitor_ceramic", "C1", ["capacitance": .double(farads)])
    bench.ground()
    bench.connect("V1.pos", "U1.vcc", "U1.rst", "R1.a")
    bench.connect("R1.b", "U1.dis", "R2.a")
    bench.connect("R2.b", "U1.thr", "U1.trig", "C1.a")
    bench.connect("V1.neg", "U1.gnd", "C1.b", "GND1.gnd")
    return bench
}

@Suite("QA: full-bridge rectifier")
struct QARectifierTests {
    @Test(arguments: [50.0, 60.0])
    func unfilteredOutputIsFullWaveAtTwiceMains(hertz: Double) {
        let bench = bridge(peak: 12, hertz: hertz, load: 1_000, capacitance: nil)
        let dt = 1 / (hertz * 400)
        let values = bench.run(5 / hertz, dt: dt).map { bench.voltage("RL.a", in: $0) }
        #expect(values.min()! > -0.1, "rectified output went negative: \(values.min()!)")
        #expect(values.max()! > 10 && values.max()! < 11.2, "peak \(values.max()!)")
        let level = values.max()! / 2
        let rises = zip(values, values.dropFirst()).filter { $0.0 < level && $0.1 >= level }.count
        #expect(rises >= 9 && rises <= 11, "\(rises) pulses in five mains cycles")
    }

    @Test(arguments: [(50.0, 470e-6, 1_000.0), (60, 470e-6, 1_000), (50, 1_000e-6, 470), (60, 220e-6, 2_200)])
    func filterCapacitorGivesTheExpectedRipple(row: (Double, Double, Double)) {
        let bench = bridge(peak: 12, hertz: row.0, load: row.2, capacitance: row.1)
        let dt = 1 / (row.0 * 400)
        let settled = bench.run(12 / row.0, dt: dt).suffix(1_600).map { bench.voltage("RL.a", in: $0) }
        let high = settled.max()!
        let ripple = high - settled.min()!
        let predicted = high / row.2 / (2 * row.0 * row.1)
        #expect(high > 9.8)
        #expect(ripple > predicted * 0.6 && ripple < predicted * 1.15, "ripple \(ripple) V, predicted \(predicted) V")
    }
}

@Suite("QA: filters and AC analysis")
struct QAFilterTests {
    @Test(arguments: [(1_000.0, 100e-9), (10_000, 10e-9), (4_700, 1e-6), (100, 10e-6), (100_000, 1e-9)])
    func rcLowPassCutoffIsWithinTwoPercent(pair: (Double, Double)) throws {
        let bench = rcLowPass(ohms: pair.0, farads: pair.1)
        let expected = 1 / (2 * Double.pi * pair.0 * pair.1)
        let sweep = CircuitAnalyzer.runFrequencySweep(
            document: bench.document,
            sourceComponentID: bench.id("IN"),
            startHz: expected / 100,
            endHz: expected * 100,
            pointsPerDecade: 20,
            probeComponentID: bench.id("C1")
        )
        let cutoff = try #require(sweep.cutoffHz)
        #expect(qaClose(cutoff, expected, within: 0.02), "cutoff \(cutoff) Hz, expected \(expected) Hz")
        let first = try #require(sweep.points.first)
        let last = try #require(sweep.points.last)
        #expect(abs(first.gainDB) < 0.1)
        #expect(abs(first.phaseDegrees) < 2)
        #expect(abs(last.gainDB + 40) < 0.5, "a first-order filter rolls off 20 dB per decade")
        #expect(abs(last.phaseDegrees + 90) < 2)
    }

    @Test func seriesRLCResonatesAtItsNaturalFrequency() throws {
        var bench = QABench()
        bench.add("function_generator", "IN", ["amplitude": .double(1)])
        bench.add("inductor", "L1", ["inductance": .double(0.01), "seriesResistance": .double(0.01)])
        bench.add("capacitor_ceramic", "C1", ["capacitance": .double(1e-6)])
        bench.resistor("R1", 10)
        bench.ground()
        bench.connect("IN.pos", "L1.a")
        bench.connect("L1.b", "C1.a")
        bench.connect("C1.b", "R1.a")
        bench.connect("R1.b", "IN.neg", "GND1.gnd")
        let sweep = CircuitAnalyzer.runFrequencySweep(
            document: bench.document,
            sourceComponentID: bench.id("IN"),
            startHz: 100,
            endHz: 30_000,
            pointsPerDecade: 100,
            probeComponentID: bench.id("R1")
        )
        let peak = try #require(sweep.points.max { $0.gainDB < $1.gainDB })
        #expect(qaClose(peak.frequencyHz, 1 / (2 * Double.pi * (0.01 * 1e-6).squareRoot()), within: 0.03))
        #expect(peak.gainDB > -1)
    }

    @Test(arguments: [(50.0, 10.0), (1_000.0, 100.0)])
    func transientSineThroughLowPassMatchesTheory(row: (Double, Double)) {
        var bench = rcLowPass(ohms: 1_000, farads: 1e-6)
        bench.set("IN", "frequency", .double(row.0))
        let dt = 1 / (row.0 * 200)
        let out = bench.run(10 / row.0, dt: dt).suffix(400).map { bench.voltage("C1.a", in: $0) }
        let gain = 1 / (1 + pow(2 * Double.pi * row.0 * 1e-3, 2)).squareRoot()
        #expect(qaClose(out.max()!, gain, within: 0.05), "amplitude \(out.max()!), theory \(gain)")
    }
}

@Suite("QA: complete circuits")
struct QACompleteCircuitTests {
    @Test(arguments: [(1_000.0, 10_000.0, 10e-6), (10_000, 47_000, 1e-6), (1_000, 100_000, 100e-6), (4_700, 4_700, 100e-9)])
    func ne555AstableFrequencyAndDuty(row: (Double, Double, Double)) throws {
        let bench = astable(r1: row.0, r2: row.1, farads: row.2)
        let expected = 1.44 / ((row.0 + 2 * row.1) * row.2)
        let duty = (row.0 + row.1) / (row.0 + 2 * row.1)
        let dt = 1 / (expected * 400)
        let samples = bench.run(8 / expected, dt: dt).map {
            ProbeSample(time: $0.time, value: bench.voltage("U1.out", in: $0))
        }
        let stats = try #require(OscilloscopeMath.stats(Array(samples.dropFirst(1_200))))
        let frequency = try #require(stats.frequencyHz)
        #expect(qaClose(frequency, expected, within: 0.05), "\(frequency) Hz, expected \(expected) Hz")
        let measured = try #require(stats.dutyCycle)
        #expect(abs(measured - duty) < 0.04, "duty \(measured), expected \(duty)")
    }

    @Test(arguments: [(10_000.0, 100e-6), (100_000, 10e-6)])
    func ne555MonostablePulseLastsElevenTenthsOfRC(row: (Double, Double)) {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.supply("TRIG", 5)
        bench.add("timer_555", "U1")
        bench.resistor("R1", row.0)
        bench.add("capacitor_ceramic", "C1", ["capacitance": .double(row.1)])
        bench.ground()
        bench.connect("V1.pos", "U1.vcc", "U1.rst", "R1.a")
        bench.connect("R1.b", "U1.thr", "U1.dis", "C1.a")
        bench.connect("TRIG.pos", "U1.trig")
        bench.connect("V1.neg", "TRIG.neg", "U1.gnd", "C1.b", "GND1.gnd")
        let expected = 1.1 * row.0 * row.1
        let dt = expected / 500
        let simulator = CircuitSimulator()
        // The simulated 555 powers up with its output high, so let that first pulse end.
        _ = bench.run(expected * 2, dt: dt, simulator: simulator)
        bench.set("TRIG", "voltage", .double(0))
        _ = bench.run(dt * 5, dt: dt, simulator: simulator)
        bench.set("TRIG", "voltage", .double(5))
        let high = bench.run(expected * 2, dt: dt, simulator: simulator).filter { bench.voltage("U1.out", in: $0) > 2.5 }.count
        let width = Double(high + 5) * dt
        #expect(qaClose(width, expected, within: 0.05), "pulse \(width) s, expected \(expected) s")
    }

    @Test func hBridgeReversesTheMotor() {
        for direction in [true, false] {
            var bench = QABench()
            bench.supply("VS", 6)
            bench.supply("VL", 5)
            bench.supply("A", direction ? 5 : 0)
            bench.supply("B", direction ? 0 : 5)
            bench.add("ic_l293d", "U1")
            bench.add("dc_motor", "M1")
            bench.ground()
            bench.connect("VS.pos", "U1.vcc2")
            bench.connect("VL.pos", "U1.vcc1", "U1.en1")
            bench.connect("A.pos", "U1.in1")
            bench.connect("B.pos", "U1.in2")
            bench.connect("U1.out1", "M1.pos")
            bench.connect("U1.out2", "M1.neg")
            bench.connect("VS.neg", "VL.neg", "A.neg", "B.neg", "U1.gnd1", "U1.gnd2", "GND1.gnd")
            let rpm = bench.reading("M1", in: bench.run(0.05, dt: 0.001).last!).motorRPM
            #expect(direction ? rpm > 0 : rpm < 0, "rpm \(rpm)")
        }
    }

    @Test func schmittTriggerHasHysteresis() {
        var bench = QABench()
        bench.supply("VCC", 5)
        bench.supply("VIN", 0)
        bench.add("ic_74hc14", "U1")
        bench.ground()
        bench.connect("VCC.pos", "U1.vcc")
        bench.connect("VIN.pos", "U1.1a")
        bench.connect("VCC.neg", "VIN.neg", "U1.gnd", "GND1.gnd")
        let simulator = CircuitSimulator()
        var trace: [Double: [Bool]] = [:]
        let rising = stride(from: 0.0, through: 5.0, by: 0.25).map { $0 }
        for volts in rising + rising.reversed() {
            bench.set("VIN", "voltage", .double(volts))
            let snapshot = bench.run(3e-4, dt: 1e-4, simulator: simulator).last!
            trace[volts, default: []].append(bench.voltage("U1.1y", in: snapshot) > 2.5)
        }
        #expect(trace[2.25]?.first != trace[2.25]?.last, "same output on the way up and down: no hysteresis")
    }

    @Test func flybackDiodeCatchesTheInductiveKick() {
        for hasDiode in [true, false] {
            var bench = QABench()
            bench.supply("V1", 12)
            bench.supply("VG", 10)
            bench.add("solenoid", "K1")
            bench.add("n_mosfet", "M1")
            bench.ground()
            bench.connect("V1.pos", "K1.a")
            bench.connect("K1.b", "M1.drain")
            bench.connect("VG.pos", "M1.gate")
            bench.connect("M1.source", "V1.neg", "VG.neg", "GND1.gnd")
            if hasDiode {
                bench.add("diode", "D1")
                bench.connect("D1.anode", "M1.drain")
                bench.connect("D1.cathode", "V1.pos")
            }
            let simulator = CircuitSimulator()
            _ = bench.run(0.02, dt: 0.0002, simulator: simulator)
            bench.set("VG", "voltage", .double(0))
            let after = bench.run(0.002, dt: 0.00001, simulator: simulator)
            let peak = after.map { bench.voltage("M1.drain", in: $0) }.max()!
            if hasDiode {
                #expect(peak < 13.5, "drain reached \(peak) V despite the flyback diode")
            } else {
                #expect(peak > 20, "no inductive kick without a diode: \(peak) V")
            }
        }
    }

    @Test(arguments: [100_000.0, 1_000, 100, 20])
    func regulatorLoadRegulation(load: Double) {
        var bench = QABench()
        bench.supply("VIN", 9)
        bench.add("regulator_lm7805", "U1")
        bench.resistor("RL", load)
        bench.ground()
        bench.connect("VIN.pos", "U1.in")
        bench.connect("U1.out", "RL.a")
        bench.connect("VIN.neg", "U1.gnd", "RL.b", "GND1.gnd")
        let snapshot = bench.solve()
        #expect(abs(bench.voltage("U1.out", in: snapshot) - 5) < 0.1)
        #expect(bench.reading("VIN", in: snapshot).current >= bench.reading("RL", in: snapshot).current * 0.999)
    }

    @Test func overloadedRegulatorRunsHotAndSaysSo() {
        var bench = QABench()
        bench.supply("VIN", 24)
        bench.add("regulator_lm7805", "U1")
        bench.resistor("RL", 5)
        bench.ground()
        bench.connect("VIN.pos", "U1.in")
        bench.connect("U1.out", "RL.a")
        bench.connect("VIN.neg", "U1.gnd", "RL.b", "GND1.gnd")
        let last = bench.run(120, dt: 0.5).last!
        #expect((last.componentTemperaturesC[bench.id("U1")] ?? 0) > 100, "19 W in a TO-220 with no heatsink stays cool")
        #expect((last.componentFailureStates[bench.id("U1")] ?? .nominal) >= .overloaded)
    }

    @Test func overloadedResistorHeatsAndIsReported() {
        var bench = QABench()
        bench.supply("V1", 24)
        bench.resistor("R1", 22, rating: 0.25)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "V1.neg", "GND1.gnd")
        let last = bench.run(60, dt: 0.5).last!
        #expect(bench.reading("R1", in: last).isOvercurrent || bench.reading("R1", in: last).isBlown)
        #expect(last.diagnostics.contains { $0.severity != .info })
    }
}

@Suite("QA: awkward circuits")
struct QAEdgeCaseTests {
    @Test func deadShortAcrossASupplyIsReportedAndFinite() {
        var bench = QABench()
        bench.supply("V1", 12)
        bench.ground()
        bench.connect("V1.pos", "V1.neg", "GND1.gnd")
        let snapshot = bench.solve()
        #expect(snapshot.qaIsFinite)
        #expect(snapshot.diagnostics.contains { $0.severity != .info })
        #expect(CircuitLinter.lint(document: bench.document, snapshot: snapshot).contains { $0.severity == .error })
    }

    @Test func floatingSubcircuitDoesNotDisturbTheGroundedOne() {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.resistor("R1", 1_000)
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "V1.neg", "GND1.gnd")
        bench.supply("V2", 9)
        bench.resistor("R2", 1_000)
        bench.connect("V2.pos", "R2.a")
        bench.connect("R2.b", "V2.neg")
        let snapshot = bench.solve()
        #expect(snapshot.isConverged)
        #expect(snapshot.qaIsFinite)
        #expect(qaClose(bench.reading("R1", in: snapshot).current, 0.005, within: 0.001))
        #expect(qaClose(bench.reading("R2", in: snapshot).current, 0.009, within: 0.01))
    }

    @Test func circuitWithNoGroundStillSolves() {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.resistor("R1", 1_000)
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "V1.neg")
        let snapshot = bench.solve()
        #expect(qaClose(bench.reading("R1", in: snapshot).current, 0.005, within: 0.001))
    }

    @Test(arguments: [("resistor", "resistance", 0.0), ("resistor", "resistance", -100.0), ("resistor", "resistance", 1e15), ("capacitor_ceramic", "capacitance", 1e-12), ("capacitor_ceramic", "capacitance", 0.0), ("capacitor_ceramic", "capacitance", 1.0), ("inductor", "inductance", 0.0), ("inductor", "inductance", 1_000.0)])
    func extremeValuesStayFinite(row: (String, String, Double)) {
        var bench = QABench()
        bench.supply("V1", 1_000)
        bench.resistor("R1", 100e6)
        bench.add(row.0, "DUT", [row.1: .double(row.2)])
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "DUT.a")
        bench.connect("DUT.b", "V1.neg", "GND1.gnd")
        #expect(bench.solve().qaIsFinite)
        let isFinite = bench.run(0.01, dt: 0.001).allSatisfy { $0.qaIsFinite }
        #expect(isFinite)
    }

    @Test func reverseBiasedElectrolyticIsFlagged() {
        var bench = QABench()
        bench.supply("V1", 12)
        bench.resistor("R1", 100)
        bench.add("capacitor_electrolytic", "C1")
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "C1.neg")
        bench.connect("C1.pos", "V1.neg", "GND1.gnd")
        let last = bench.run(0.1, dt: 0.001).last!
        let findings = last.diagnostics + CircuitLinter.lint(document: bench.document, snapshot: last)
        #expect(findings.contains { $0.componentID == bench.id("C1") && $0.severity != .info })
    }

    private func charged(volts: Double, rating: Double) -> (QABench, SimulationSnapshot) {
        var bench = QABench()
        bench.supply("V1", volts)
        bench.resistor("R1", 100)
        bench.add("capacitor_electrolytic", "C1", ["maxVoltage": .double(rating)])
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "C1.pos")
        bench.connect("C1.neg", "V1.neg", "GND1.gnd")
        return (bench, bench.run(0.5, dt: 0.001).last!)
    }

    @Test func capacitorOverItsEditedVoltageRatingIsOverloaded() {
        let (bench, snapshot) = charged(volts: 20, rating: 10)
        #expect((snapshot.componentFailureStates[bench.id("C1")] ?? .nominal) >= .overloaded)
    }

    @Test func capacitorWithinItsEditedVoltageRatingIsNominal() {
        let (bench, snapshot) = charged(volts: 30, rating: 100)
        #expect((snapshot.componentFailureStates[bench.id("C1")] ?? .nominal) < .overloaded)
    }

    @Test func overVoltageCapacitorIsExplainedToTheUser() {
        let (bench, snapshot) = charged(volts: 30, rating: 10)
        let findings = snapshot.diagnostics + CircuitLinter.lint(document: bench.document, snapshot: snapshot)
        #expect(findings.contains { $0.componentID == bench.id("C1") && $0.severity != .info })
    }

    @Test func legacyVoltageRatingKeyStillTriggersOverVoltageWarningAndStress() {
        var bench = QABench()
        bench.supply("V1", 15)
        bench.resistor("R1", 100)
        bench.add("capacitor_electrolytic", "C1", ["voltageRating": .double(10)])
        bench.ground()
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "C1.pos")
        bench.connect("C1.neg", "V1.neg", "GND1.gnd")
        let snapshot = bench.run(0.5, dt: 0.001).last!
        #expect((snapshot.componentFailureStates[bench.id("C1")] ?? .nominal) >= .overloaded)
        #expect(snapshot.diagnostics.contains { $0.componentID == bench.id("C1") && $0.severity == .warning })
    }

    @Test func rapidSwitchTogglingNeverDesynchronises() {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.add("switch_spst", "S1")
        bench.resistor("R1", 1_000)
        bench.ground()
        bench.connect("V1.pos", "S1.a")
        bench.connect("S1.b", "R1.a")
        bench.connect("R1.b", "V1.neg", "GND1.gnd")
        let simulator = CircuitSimulator()
        for index in 0..<500 {
            let isClosed = index % 2 == 0
            bench.set("S1", "closed", .bool(isClosed))
            let snapshot = simulator.step(document: bench.document, dt: 0.0001)
            #expect((bench.reading("R1", in: snapshot).current > 0.004) == isClosed, "toggle \(index)")
        }
    }

    @Test func resetReturnsTheSimulatorToTimeZero() {
        let bench = rcLowPass(ohms: 1_000, farads: 1e-3)
        let simulator = CircuitSimulator()
        let first = simulator.step(document: bench.document, dt: 0.001)
        _ = bench.run(0.1, dt: 0.001, simulator: simulator)
        simulator.reset()
        let again = simulator.step(document: bench.document, dt: 0.001)
        #expect(again.time == first.time)
        #expect(abs(bench.voltage("C1.a", in: again) - bench.voltage("C1.a", in: first)) < 1e-9)
    }

    @Test(arguments: [0.0, -1.0, 1e-12, 10.0])
    func oddTimeStepsDoNotBreakTheSolver(dt: Double) {
        let bench = rcLowPass(ohms: 1_000, farads: 1e-6)
        #expect(CircuitSimulator().step(document: bench.document, dt: dt).qaIsFinite)
    }

    @Test func wireToADeletedPartIsIgnored() {
        var bench = QABench()
        bench.supply("V1", 5)
        bench.resistor("R1", 1_000)
        bench.connect("V1.pos", "R1.a")
        bench.connect("R1.b", "V1.neg")
        var document = bench.document
        document.components.removeAll { $0.label == "R1" }
        #expect(CircuitSimulator().solveDC(document: document).qaIsFinite)
    }
}
