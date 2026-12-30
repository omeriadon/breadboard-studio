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

private struct Divider {
    let supply = part("dc_voltage_source", "V1", x: 0, ["voltage": .double(10), "internalResistance": .double(0.001)])
    let top = part("resistor", "R1", x: 20, ["resistance": .double(1_000)])
    let bottom: ComponentInstance
    let zero = part("ground", "GND", x: 60)

    init(bottomOhms: Double = 1_000) {
        bottom = part("resistor", "R2", x: 40, ["resistance": .double(bottomOhms)])
    }

    var document: CircuitDocument {
        CircuitDocument(components: [supply, top, bottom, zero], wires: [
            wire(supply, "pos", top, "a"), wire(top, "b", bottom, "a"),
            wire(bottom, "b", zero, "gnd"), wire(supply, "neg", zero, "gnd")
        ])
    }

    var output: AnalysisProbe { .pin(componentID: bottom.id, pinID: "a") }
}

private func run(_ checks: [CircuitCheck], _ document: CircuitDocument) -> TestbenchReport {
    CircuitTestbench(name: "bench", assertions: checks.enumerated().map {
        CircuitAssertion(name: "check \($0.offset + 1)", check: $0.element)
    }).run(document: document)
}

private func transient(
    _ probe: AnalysisProbe,
    _ measurement: TransientMeasurement,
    duration: Double,
    step: Double,
    settle: Double = 0,
    _ range: TestbenchRange
) -> CircuitCheck {
    .transient(probe: probe, measurement: measurement, duration: duration, timeStep: step, settle: settle, range: range)
}

private func square(_ period: Double, high: Double) -> [WaveformSample] {
    (0..<1_000).map { index in
        let time = Double(index) * period / 100
        let phase = (time / period).truncatingRemainder(dividingBy: 1)
        return WaveformSample(time: time, value: phase < high ? 5 : 0)
    }
}

@Suite struct CircuitTestbenchTests {
    @Test func dcDividerPasses() {
        let divider = Divider()
        let report = run([
            .dcVoltage(probe: divider.output, range: .within(0.01, of: 5)),
            .dcCurrent(componentID: divider.top.id, range: .within(1e-5, of: 0.005))
        ], divider.document)
        #expect(report.passed, "\(report.summary)")
        #expect(abs((report.results[0].measured ?? 0) - 5) < 0.01)
    }

    @Test func intentionalFailureIsReported() {
        let divider = Divider(bottomOhms: 3_000)
        let report = run([.dcVoltage(probe: divider.output, range: .within(0.1, of: 5))], divider.document)
        #expect(!report.passed)
        #expect(report.failures.count == 1)
        #expect(report.results[0].summary.hasPrefix("FAIL check 1: measured 7.5"))
        #expect(report.summary.contains("0 of 1"))
    }

    @Test func aMissingProbeFailsWithoutAMeasurement() {
        let report = run([.dcVoltage(probe: .net("NOPE"), range: .atLeast(0))], Divider().document)
        #expect(!report.passed)
        #expect(report.results[0].measured == nil)
    }

    @Test func anEmptyTestbenchDoesNotPass() {
        #expect(!run([], Divider().document).passed)
    }

    @Test func rcLowPassCutoffAndGain() {
        let source = part("function_generator", "V1", x: 0, ["amplitude": .double(1), "frequency": .double(100)])
        let series = part("resistor", "R1", x: 20, ["resistance": .double(1_000)])
        let shunt = part("capacitor_ceramic", "C1", x: 40, ["capacitance": .double(159.155e-9)])
        let zero = part("ground", "GND", x: 60)
        let document = CircuitDocument(components: [source, series, shunt, zero], wires: [
            wire(source, "pos", series, "a"), wire(series, "b", shunt, "a"),
            wire(shunt, "b", zero, "gnd"), wire(source, "neg", zero, "gnd")
        ])
        let probe = AnalysisProbe.component(shunt.id)
        func ac(_ measurement: ACMeasurement, _ range: TestbenchRange) -> CircuitCheck {
            .ac(sourceComponentID: source.id, probe: probe, startHz: 10, endHz: 100_000, measurement: measurement, range: range)
        }
        let report = run([
            ac(.cutoffHz, .within(15, of: 1_000)),
            ac(.passbandGainDB, .within(0.05, of: 0)),
            ac(.gainDB(atHz: 10_000), .within(0.3, of: -20))
        ], document)
        #expect(report.passed, "\(report.summary)")
    }

    @Test func clockFrequencyAndDutyCycle() {
        let clock = part("clock_generator", "CLK", x: 0, ["frequencyHz": .double(1_000), "dutyCycle": .double(0.25)])
        let load = part("resistor", "R1", x: 20, ["resistance": .double(10_000)])
        let zero = part("ground", "GND", x: 40)
        let document = CircuitDocument(components: [clock, load, zero], wires: [
            wire(clock, "out", load, "a"), wire(load, "b", zero, "gnd"), wire(clock, "gnd", zero, "gnd")
        ])
        let probe = AnalysisProbe.component(load.id)
        let report = run([
            transient(probe, .frequency, duration: 0.005, step: 1e-5, .within(20, of: 1_000)),
            transient(probe, .dutyCycle, duration: 0.005, step: 1e-5, .within(0.03, of: 0.25))
        ], document)
        #expect(report.passed, "\(report.summary)")
    }

    @Test func timer555AstableFrequencyAndDutyCycle() {
        let supply = part("dc_voltage_source", "V1", x: 0, ["voltage": .double(5)])
        let timer = part("timer_555", "U1", x: 20)
        let ra = part("resistor", "RA", x: 40, ["resistance": .double(10_000)])
        let rb = part("resistor", "RB", x: 60, ["resistance": .double(10_000)])
        let timing = part("capacitor_ceramic", "C1", x: 80, ["capacitance": .double(100e-9)])
        let zero = part("ground", "GND", x: 100)
        let document = CircuitDocument(components: [supply, timer, ra, rb, timing, zero], wires: [
            wire(supply, "pos", timer, "vcc"), wire(supply, "neg", zero, "gnd"), wire(timer, "gnd", zero, "gnd"),
            wire(timer, "rst", timer, "vcc"), wire(timer, "vcc", ra, "a"), wire(ra, "b", timer, "dis"),
            wire(timer, "dis", rb, "a"), wire(rb, "b", timer, "thr"), wire(timer, "thr", timer, "trig"),
            wire(timer, "trig", timing, "a"), wire(timing, "b", zero, "gnd")
        ])
        // f = 1.44 / ((RA + 2·RB)·C) = 480 Hz, high for (RA + RB) / (RA + 2·RB) of it.
        let probe = AnalysisProbe.pin(componentID: timer.id, pinID: "out")
        let report = run([
            transient(probe, .frequency, duration: 0.02, step: 2e-5, settle: 0.005, .within(15, of: 481)),
            transient(probe, .dutyCycle, duration: 0.02, step: 2e-5, settle: 0.005, .within(0.03, of: 2.0 / 3))
        ], document)
        #expect(report.passed, "\(report.summary)")
    }

    @Test func rcStepRiseTime() {
        let source = part("dc_voltage_source", "V1", x: 0, ["voltage": .double(5), "internalResistance": .double(0.001)])
        let series = part("resistor", "R1", x: 20, ["resistance": .double(1_000)])
        let shunt = part("capacitor_ceramic", "C1", x: 40, ["capacitance": .double(1e-6)])
        let zero = part("ground", "GND", x: 60)
        let document = CircuitDocument(components: [source, series, shunt, zero], wires: [
            wire(source, "pos", series, "a"), wire(series, "b", shunt, "a"),
            wire(shunt, "b", zero, "gnd"), wire(source, "neg", zero, "gnd")
        ])
        // 2.2 RC from 10 % to 90 %.
        let report = run([
            transient(.component(shunt.id), .riseTime, duration: 0.01, step: 2e-5, .within(1.5e-4, of: 2.2e-3)),
            transient(.component(shunt.id), .overshootPercent, duration: 0.01, step: 2e-5, .atMost(1)),
            transient(.component(shunt.id), .maximum, duration: 0.01, step: 2e-5, .within(0.05, of: 5))
        ], document)
        #expect(report.passed, "\(report.summary)")
    }

    @Test func safeCircuitPassesTheDamageCheck() {
        let report = run([
            .noDamage(duration: nil, timeStep: 1e-3),
            .maximumTemperature(limitC: 40, duration: nil, timeStep: 1e-3)
        ], Divider().document)
        #expect(report.passed, "\(report.summary)")
    }

    @Test func overloadedResistorFailsTheDamageCheck() {
        let divider = Divider(bottomOhms: 10)
        var document = divider.document
        document.components[1].properties["resistance"] = .double(10)
        let report = run([
            .noDamage(duration: nil, timeStep: 1e-3),
            .maximumTemperature(limitC: 100, duration: nil, timeStep: 1e-3),
            .noDamage(duration: 0.1, timeStep: 0.01)
        ], document)
        #expect(report.failures.count == 3)
        #expect(report.results[0].summary.contains("R1 is overloaded"))
        #expect((report.results[1].measured ?? 0) > 500)
    }

    @Test func tooManyStepsFailsInsteadOfHanging() {
        let divider = Divider()
        let report = run([transient(divider.output, .average, duration: 1_000, step: 1e-6, .atLeast(0))], divider.document)
        #expect(!report.passed)
    }

    @Test func testbenchAndReportAreCodable() throws {
        let divider = Divider()
        let bench = CircuitTestbench(name: "lab", assertions: [
            CircuitAssertion(name: "out", check: .dcVoltage(probe: divider.output, range: .within(0.1, of: 5))),
            CircuitAssertion(name: "cool", check: .noDamage(duration: nil, timeStep: 1e-3))
        ])
        let decoded = try JSONDecoder().decode(CircuitTestbench.self, from: JSONEncoder().encode(bench))
        #expect(decoded == bench)
        let report = decoded.run(document: divider.document)
        let restored = try JSONDecoder().decode(TestbenchReport.self, from: JSONEncoder().encode(report))
        #expect(restored == report && restored.passed)
    }

    @Test func measuresASquareWave() throws {
        let samples = square(1e-3, high: 0.4)
        #expect(abs(try #require(CircuitTestbench.measure(.frequency, in: samples)) - 1_000) < 1)
        #expect(abs(try #require(CircuitTestbench.measure(.dutyCycle, in: samples)) - 0.4) < 0.01)
        #expect(CircuitTestbench.measure(.ripple, in: samples) == 5)
        #expect(abs(try #require(CircuitTestbench.measure(.average, in: samples)) - 2) < 0.01)
        #expect(try #require(CircuitTestbench.measure(.fallTime, in: samples)) < 1e-5)
    }

    @Test func measuresOvershoot() throws {
        let values = [0.0, 0.5, 1.2, 0.9, 1.05] + Array(repeating: 1.0, count: 20)
        let samples = values.enumerated().map { WaveformSample(time: Double($0.offset), value: $0.element) }
        #expect(abs(try #require(CircuitTestbench.measure(.overshootPercent, in: samples)) - 20) < 0.001)
    }

    @Test func flatWaveformHasNoFrequency() {
        let samples = (0..<10).map { WaveformSample(time: Double($0), value: 1) }
        #expect(CircuitTestbench.measure(.frequency, in: samples) == nil)
        #expect(CircuitTestbench.measure(.riseTime, in: samples) == nil)
    }

    @Test func phaseMarginAtUnityGain() throws {
        let points = [
            FrequencyPoint(frequencyHz: 10, gainDB: 20, phaseDegrees: -90),
            FrequencyPoint(frequencyHz: 100, gainDB: 0.001, phaseDegrees: -135),
            FrequencyPoint(frequencyHz: 1_000, gainDB: -20, phaseDegrees: -170)
        ]
        #expect(abs(try #require(CircuitTestbench.measure(.phaseMarginDegrees, in: points)) - 45) < 0.1)
        #expect(CircuitTestbench.measure(.phaseMarginDegrees, in: [points[0]]) == nil)
    }
}
