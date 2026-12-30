import AppKit
import CircuitCore
import Foundation
import Testing
@testable import BreadboardStudioApp
@testable import CircuitEngine

struct ScopeStatsAndVCDTests {
    /// 100 Hz sine, 2 V amplitude on a 1 V offset, ten periods.
    private let sine = (0...2000).map { index -> ProbeSample in
        let time = Double(index) * 0.00005
        return ProbeSample(time: time, value: 1 + 2 * sin(2 * .pi * 100 * time))
    }

    /// 1 kHz, 0…5 V, high for a quarter of each period.
    private let pwm = (0...2000).map { index in
        ProbeSample(time: Double(index) * 0.000005, value: index % 200 < 50 ? 5.0 : 0.0)
    }

    private func close(_ a: Double?, _ b: Double, _ tolerance: Double) -> Bool {
        a.map { abs($0 - b) <= tolerance } ?? false
    }

    // MARK: - Statistics

    @Test func sineStatistics() throws {
        let stats = try #require(OscilloscopeMath.stats(sine))
        #expect(close(stats.average, 1, 0.01))
        #expect(close(stats.rms, (1.0 + 2.0).squareRoot(), 0.01))
        #expect(close(stats.peakToPeak, 4, 0.01))
        #expect(close(stats.minimum, -1, 0.01))
        #expect(close(stats.maximum, 3, 0.01))
        #expect(close(stats.frequencyHz, 100, 0.1))
        #expect(close(stats.dutyCycle, 0.5, 0.01))
    }

    @Test func quarterDutySquareStatistics() throws {
        let stats = try #require(OscilloscopeMath.stats(pwm))
        #expect(close(stats.average, 1.25, 0.02))
        #expect(close(stats.rms, 2.5, 0.02))
        #expect(close(stats.peakToPeak, 5, 1e-9))
        #expect(close(stats.frequencyHz, 1000, 0.5))
        #expect(close(stats.dutyCycle, 0.25, 0.005))
    }

    @Test func flatAndEmptyTracesHaveNoPeriod() throws {
        #expect(OscilloscopeMath.stats([]) == nil)
        let flat = (0..<10).map { ProbeSample(time: Double($0), value: 3.3) }
        let stats = try #require(OscilloscopeMath.stats(flat))
        #expect(close(stats.average, 3.3, 1e-9))
        #expect(stats.frequencyHz == nil)
        #expect(stats.dutyCycle == nil)
    }

    // MARK: - Triggering

    @Test func risingAndFallingCrossings() {
        let rising = OscilloscopeMath.crossings(in: sine, level: 1, edge: .rising, hysteresis: 0.1)
        let falling = OscilloscopeMath.crossings(in: sine, level: 1, edge: .falling, hysteresis: 0.1)
        // The first rising edge starts on the level, so it never armed.
        #expect(rising.count == 9 || rising.count == 10)
        #expect(close(rising.first, 0.01, 1e-5))
        #expect(close(falling.first, 0.005, 1e-5))
        #expect(falling.count == 10)
    }

    @Test func crossingIsInterpolatedAndNoiseCountsOnce() {
        let samples = [0.0, 2, 0.9, 1.1, 0.95, 1.05, 2].enumerated().map {
            ProbeSample(time: Double($0.offset), value: $0.element)
        }
        let times = OscilloscopeMath.crossings(in: samples, level: 1, edge: .rising, hysteresis: 0.5)
        #expect(times == [0.5])
    }

    @Test func triggerWindowLocksOnTheSamePhase() throws {
        let window = try #require(OscilloscopeMath.triggerWindow(in: sine, level: 1, edge: .rising, width: 0.03))
        #expect(close(window.end - window.start, 0.03, 1e-9))
        #expect(close(window.triggerTime - window.start, 0.006, 1e-9))
        #expect(close(OscilloscopeMath.value(at: window.triggerTime, in: sine), 1, 0.01))

        // A shorter, later buffer still locks at a whole number of periods.
        let earlier = Array(sine.prefix(1500))
        let other = try #require(OscilloscopeMath.triggerWindow(in: earlier, level: 1, edge: .rising, width: 0.03))
        let periods = (window.triggerTime - other.triggerTime) / 0.01
        #expect(abs(periods - periods.rounded()) < 1e-3)

        #expect(OscilloscopeMath.triggerWindow(in: sine, level: 10, edge: .rising, width: 0.03) == nil)
        #expect(OscilloscopeMath.triggerWindow(in: sine, level: 1, edge: .falling, width: 1) == nil)
    }

    // MARK: - Cursors

    @Test func cursorDeltas() {
        let ramp = (0...10).map { ProbeSample(time: Double($0) * 0.001, value: Double($0) * 0.5) }
        let measured = OscilloscopeMath.cursors(timeA: 0.0025, timeB: 0.0065, in: ramp)
        #expect(close(measured.deltaTime, 0.004, 1e-12))
        #expect(close(measured.inverseDeltaHz, 250, 1e-6))
        #expect(close(measured.deltaValue, 2, 1e-9))

        let reversed = OscilloscopeMath.cursors(timeA: 0.0065, timeB: 0.0025, in: ramp)
        #expect(close(reversed.deltaTime, -0.004, 1e-12))
        #expect(close(reversed.inverseDeltaHz, 250, 1e-6))

        let coincident = OscilloscopeMath.cursors(timeA: 0.001, timeB: 0.001, in: ramp)
        #expect(coincident.inverseDeltaHz == nil)
        #expect(OscilloscopeMath.cursors(timeA: -1, timeB: 0.001, in: ramp).deltaValue == nil)
    }

    // MARK: - VCD

    private func capture(_ names: [String]) -> LogicCapture {
        LogicCapture(traces: names.map { name in
            LogicTrace(name: name, transitions: [
                LogicTransition(time: 1e-6, state: .low),
                LogicTransition(time: 2.5e-6, state: .rising),
                LogicTransition(time: 4e-6, state: .highImpedance),
            ])
        }, duration: 1e-5)
    }

    @Test func vcdHeaderDeclarationsAndTransitions() {
        let text = VCDExporter.export(capture(["TX", "CLK"]), date: Date(timeIntervalSince1970: 0))
        #expect(text.hasPrefix("$date 1970-01-01T00:00:00Z $end\n$version Breadboard Studio $end\n$timescale 1 ns $end\n"))
        #expect(text.contains("$scope module logic $end\n$var wire 1 ! TX $end\n$var wire 1 \" CLK $end\n$upscope $end\n$enddefinitions $end\n"))
        #expect(text.hasSuffix("#0\n$dumpvars\nx!\nx\"\n$end\n#1000\n0!\n0\"\n#2500\n1!\n1\"\n#4000\nz!\nz\"\n#10000\n"))
    }

    @Test func vcdNamesAreEscapedAndUnique() {
        let text = VCDExporter.export(capture(["my net $end", "my_net__end", "", "Ω"]))
        #expect(text.contains("! my_net__end $end"))
        #expect(text.contains("\" my_net__end_2 $end"))
        #expect(text.contains("# signal $end"))
        #expect(text.contains("$ _ $end"))
        #expect(!text.contains("$date"))
    }

    @Test func vcdIdentifiersStayPrintableAndDistinct() {
        let codes = (0..<300).map(VCDExporter.identifier)
        #expect(Set(codes).count == 300)
        #expect(codes.allSatisfy { $0.unicodeScalars.allSatisfy { (33...126).contains($0.value) } })
    }

    // MARK: - Issue pill

    @Test @MainActor func issuePillHidesForACleanCircuit() {
        let pill = IssuePillView()
        #expect(pill.isHidden)
        pill.update([SimulationDiagnostic(severity: .info, message: "note")])
        #expect(pill.isHidden)

        let issues = [
            SimulationDiagnostic(severity: .warning, message: "a"),
            SimulationDiagnostic(severity: .error, message: "b"),
            SimulationDiagnostic(severity: .warning, message: "c"),
        ]
        #expect(IssueList.title(for: issues) == "1 Error · 2 Warnings")
        #expect(IssueList.issues(in: issues).map(\.message) == ["b", "a", "c"])
        #expect(pill.update(issues))
        #expect(!pill.isHidden)
        #expect(pill.update([]))
        #expect(pill.isHidden)
    }

    // MARK: - Sensor stimulus

    @Test @MainActor func sensorStimulusRanges() throws {
        let document = CircuitDocument()
        func target(_ typeID: String) throws -> LiveTunableTarget {
            let part = ComponentInstance(typeID: typeID, label: "U1", position: .zero)
            return try #require(LiveTunableResolver.resolve(for: part, in: document))
        }
        let light = try target("photoresistor")
        #expect(light.formattedReadout(0.25) == "250 lux")
        #expect(try target("thermistor_ntc").range == -20...120)
        #expect(try target("sensor_tmp36").range == -20...120)
        #expect(try target("sensor_hcsr04").range == 2...400)
        let motion = try target("sensor_pir")
        #expect(motion.isToggle && motion.currentValue == 0)
    }

    @Test @MainActor func newSymbolsResolve() {
        for name in ["record.circle", "ruler", "info.circle", "square.and.arrow.up", "xmark.octagon.fill", "exclamationmark.triangle.fill"] {
            #expect(SFGiantIconBridge.resolveSFName(name) != nil, "\(name)")
        }
    }
}
