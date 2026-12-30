import Foundation
import CircuitCore

/// The accepted values of a measurement. A missing bound is not checked.
public struct TestbenchRange: Codable, Sendable, Hashable {
    public var minimum: Double?
    public var maximum: Double?

    public init(minimum: Double? = nil, maximum: Double? = nil) {
        self.minimum = minimum
        self.maximum = maximum
    }

    public static func within(_ value: Double, of target: Double) -> TestbenchRange {
        TestbenchRange(minimum: target - value, maximum: target + value)
    }

    public static func atLeast(_ minimum: Double) -> TestbenchRange {
        TestbenchRange(minimum: minimum)
    }

    public static func atMost(_ maximum: Double) -> TestbenchRange {
        TestbenchRange(maximum: maximum)
    }

    public func contains(_ value: Double) -> Bool {
        value.isFinite && value >= (minimum ?? -.infinity) && value <= (maximum ?? .infinity)
    }

    public var summary: String {
        switch (minimum, maximum) {
        case let (low?, high?): return "\(Self.text(low)) to \(Self.text(high))"
        case let (low?, nil): return "at least \(Self.text(low))"
        case let (nil, high?): return "at most \(Self.text(high))"
        default: return "any value"
        }
    }

    static func text(_ value: Double) -> String {
        String(format: "%.6g", value)
    }
}

/// What to read from a transient waveform.
public enum TransientMeasurement: String, Codable, Sendable, CaseIterable {
    /// Seconds from 10 % to 90 % of the first rising edge.
    case riseTime
    /// Seconds from 90 % to 10 % of the first falling edge.
    case fallTime
    /// How far a step goes past where it settles, as a percentage of the step.
    case overshootPercent
    /// Peak to peak volts.
    case ripple
    /// Hertz, from rising crossings of the mid level.
    case frequency
    /// The fraction of each period spent above the mid level, from 0 to 1.
    case dutyCycle
    case minimum
    case maximum
    case average
}

/// What to read from a small-signal frequency response.
public enum ACMeasurement: Codable, Sendable, Hashable {
    /// The −3 dB frequency below the peak gain, in hertz.
    case cutoffHz
    /// The peak gain in dB.
    case passbandGainDB
    case gainDB(atHz: Double)
    /// 180° plus the phase where the gain falls through 0 dB.
    case phaseMarginDegrees
}

public enum CircuitCheck: Codable, Sendable, Hashable {
    case dcVoltage(probe: AnalysisProbe, range: TestbenchRange)
    case dcCurrent(componentID: UUID, range: TestbenchRange)
    /// Measurements ignore everything before `settle` seconds.
    case transient(
        probe: AnalysisProbe,
        measurement: TransientMeasurement,
        duration: Double,
        timeStep: Double,
        settle: Double,
        range: TestbenchRange
    )
    case ac(
        sourceComponentID: UUID,
        probe: AnalysisProbe,
        startHz: Double,
        endHz: Double,
        measurement: ACMeasurement,
        range: TestbenchRange
    )
    /// No part is overloaded, shut down or blown. A `nil` duration checks the DC operating point.
    case noDamage(duration: Double?, timeStep: Double)
    /// No part gets hotter than `limitC`. A `nil` duration checks the temperatures it settles at.
    case maximumTemperature(limitC: Double, duration: Double?, timeStep: Double)
}

public struct CircuitAssertion: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var check: CircuitCheck

    public init(id: UUID = UUID(), name: String, check: CircuitCheck) {
        self.id = id
        self.name = name
        self.check = check
    }
}

public struct TestbenchResult: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var passed: Bool
    /// `nil` when there was nothing to measure.
    public var measured: Double?
    public var expected: String
    public var summary: String
}

public struct TestbenchReport: Codable, Sendable, Hashable {
    public var name: String
    public var results: [TestbenchResult]

    public var passed: Bool {
        !results.isEmpty && results.allSatisfy(\.passed)
    }

    public var failures: [TestbenchResult] {
        results.filter { !$0.passed }
    }

    public var summary: String {
        let head = "\(name): \(results.count - failures.count) of \(results.count) checks passed."
        return ([head] + results.map(\.summary)).joined(separator: "\n")
    }
}

public struct WaveformSample: Sendable, Equatable {
    public var time: Double
    public var value: Double

    public init(time: Double, value: Double) {
        self.time = time
        self.value = value
    }
}

/// A list of things that must be true of a circuit, checked by simulating it.
/// Running one never changes the document.
public struct CircuitTestbench: Codable, Sendable, Hashable {
    /// The most solver steps one transient assertion may take.
    public static let maximumSteps = 200_000

    public var name: String
    public var assertions: [CircuitAssertion]

    public init(name: String, assertions: [CircuitAssertion]) {
        self.name = name
        self.assertions = assertions
    }

    public func run(document: CircuitDocument, catalog: ComponentCatalog = .shared) -> TestbenchReport {
        TestbenchReport(name: name, results: assertions.map { evaluate($0, document, catalog) })
    }

    // MARK: - Checks

    private struct Outcome {
        var passed: Bool
        var measured: Double?
        var expected: String
        var detail: String

        static func missing(_ expected: String, _ reason: String) -> Outcome {
            Outcome(passed: false, measured: nil, expected: expected, detail: reason)
        }

        static func compare(_ value: Double?, _ range: TestbenchRange, unit: String, missing reason: String) -> Outcome {
            guard let value, value.isFinite else {
                return .missing(range.summary, reason)
            }
            let shown = "\(TestbenchRange.text(value)) \(unit)".trimmingCharacters(in: .whitespaces)
            return Outcome(passed: range.contains(value), measured: value, expected: range.summary, detail: "measured \(shown), expected \(range.summary)")
        }
    }

    private func evaluate(_ assertion: CircuitAssertion, _ document: CircuitDocument, _ catalog: ComponentCatalog) -> TestbenchResult {
        let outcome = outcome(of: assertion.check, document, catalog)
        return TestbenchResult(
            id: assertion.id,
            name: assertion.name,
            passed: outcome.passed,
            measured: outcome.measured,
            expected: outcome.expected,
            summary: "\(outcome.passed ? "PASS" : "FAIL") \(assertion.name): \(outcome.detail)"
        )
    }

    private func outcome(of check: CircuitCheck, _ document: CircuitDocument, _ catalog: ComponentCatalog) -> Outcome {
        switch check {
        case let .dcVoltage(probe, range):
            let snapshot = CircuitSimulator().solveDC(document: document, catalog: catalog)
            guard snapshot.isConverged else {
                return .missing(range.summary, "the DC solution did not converge")
            }
            return .compare(probe.voltage(in: snapshot, document: document), range, unit: "V", missing: "the probe names nothing in the circuit")

        case let .dcCurrent(componentID, range):
            let snapshot = CircuitSimulator().solveDC(document: document, catalog: catalog)
            guard snapshot.isConverged else {
                return .missing(range.summary, "the DC solution did not converge")
            }
            return .compare(snapshot.componentTelemetry[componentID]?.current, range, unit: "A", missing: "there is no such part")

        case let .transient(probe, measurement, duration, timeStep, settle, range):
            guard let samples = waveform(probe, duration: duration, timeStep: timeStep, document, catalog) else {
                return .missing(range.summary, "the transient could not be simulated: check the probe, duration and time step")
            }
            let value = Self.measure(measurement, in: samples.filter { $0.time >= settle })
            return .compare(value, range, unit: "", missing: "the waveform has no \(measurement.rawValue)")

        case let .ac(sourceID, probe, startHz, endHz, measurement, range):
            let points = CircuitAnalyzer.frequencyResponse(
                document: document, sourceComponentID: sourceID, startHz: startHz, endHz: endHz,
                pointsPerDecade: 100, probe: probe, catalog: catalog
            )
            let value = Self.measure(measurement, in: points)
            return .compare(value, range, unit: "", missing: "the frequency response has no such value")

        case let .noDamage(duration, timeStep):
            let expected = "no overloaded or blown parts"
            guard let run = thermal(duration: duration, timeStep: timeStep, document, catalog) else {
                return .missing(expected, "the circuit could not be simulated")
            }
            let damaged = run.states.filter { $0.value >= .overloaded }
            let names = damaged
                .map { entry in "\(document.component(id: entry.key)?.label ?? "a part") is \(entry.value.rawValue)" }
                .sorted()
            return Outcome(
                passed: damaged.isEmpty,
                measured: Double(damaged.count),
                expected: expected,
                detail: damaged.isEmpty ? "every part is within its ratings" : names.joined(separator: ", ")
            )

        case let .maximumTemperature(limitC, duration, timeStep):
            let range = TestbenchRange.atMost(limitC)
            guard let run = thermal(duration: duration, timeStep: timeStep, document, catalog) else {
                return .missing(range.summary, "the circuit could not be simulated")
            }
            return .compare(run.hottest, range, unit: "°C", missing: "no part has a thermal model")
        }
    }

    // MARK: - Simulation

    private static func stepCount(duration: Double, timeStep: Double) -> Int? {
        guard duration > 0, timeStep > 0, duration.isFinite, timeStep.isFinite else {
            return nil
        }
        let count = (duration / timeStep).rounded(.up)
        guard count <= Double(maximumSteps) else {
            return nil
        }
        return Int(count)
    }

    private func waveform(
        _ probe: AnalysisProbe,
        duration: Double,
        timeStep: Double,
        _ document: CircuitDocument,
        _ catalog: ComponentCatalog
    ) -> [WaveformSample]? {
        guard let count = Self.stepCount(duration: duration, timeStep: timeStep) else {
            return nil
        }
        let simulator = CircuitSimulator()
        var samples: [WaveformSample] = []
        samples.reserveCapacity(count)
        for _ in 0..<count {
            let snapshot = simulator.step(document: document, dt: timeStep, catalog: catalog)
            guard snapshot.isConverged, let value = probe.voltage(in: snapshot, document: document) else {
                return nil
            }
            samples.append(WaveformSample(time: snapshot.time, value: value))
        }
        return samples
    }

    /// The worst state of every part over the run, and the highest temperature reached.
    private func thermal(
        duration: Double?,
        timeStep: Double,
        _ document: CircuitDocument,
        _ catalog: ComponentCatalog
    ) -> (states: [UUID: ComponentFailureState], hottest: Double?)? {
        var states: [UUID: ComponentFailureState] = [:]
        var hottest: Double?
        func record(_ snapshot: SimulationSnapshot) {
            states.merge(snapshot.componentFailureStates) { max($0, $1) }
            if let peak = snapshot.componentTemperaturesC.values.max() {
                hottest = max(hottest ?? peak, peak)
            }
        }
        guard let duration else {
            let snapshot = CircuitSimulator().solveDC(document: document, catalog: catalog)
            guard snapshot.isConverged else {
                return nil
            }
            record(snapshot)
            return (states, hottest)
        }
        guard let count = Self.stepCount(duration: duration, timeStep: timeStep) else {
            return nil
        }
        let simulator = CircuitSimulator()
        for _ in 0..<count {
            let snapshot = simulator.step(document: document, dt: timeStep, catalog: catalog)
            guard snapshot.isConverged else {
                return nil
            }
            record(snapshot)
        }
        return (states, hottest)
    }

    // MARK: - Measurements

    public static func measure(_ measurement: TransientMeasurement, in samples: [WaveformSample]) -> Double? {
        let values = samples.map(\.value)
        guard samples.count > 1, let low = values.min(), let high = values.max(), let first = values.first else {
            return nil
        }
        let tail = values.suffix(max(values.count / 10, 1))
        let settled = tail.reduce(0, +) / Double(tail.count)

        switch measurement {
        case .minimum:
            return low
        case .maximum:
            return high
        case .average:
            return values.reduce(0, +) / Double(values.count)
        case .ripple:
            return high - low
        case .overshootPercent:
            let step = settled - first
            guard abs(step) > 1e-9 else {
                return nil
            }
            let peak = step > 0 ? high - settled : settled - low
            return max(peak, 0) / abs(step) * 100
        case .riseTime, .fallTime:
            // A step is measured between where it starts and settles, so ringing does not move the levels.
            let isStep = abs(settled - first) > (high - low) / 2
            let bottom = isStep ? min(first, settled) : low
            let top = isStep ? max(first, settled) : high
            guard top - bottom > 1e-9 else {
                return nil
            }
            let ten = bottom + 0.1 * (top - bottom)
            let ninety = bottom + 0.9 * (top - bottom)
            let isRise = measurement == .riseTime
            let start = isRise ? ten : ninety
            let end = isRise ? ninety : ten
            guard let begin = crossings(of: start, rising: isRise, in: samples).first,
                  let finish = crossings(of: end, rising: isRise, in: samples).first(where: { $0 >= begin }) else {
                return nil
            }
            return finish - begin
        case .frequency:
            let edges = crossings(of: (low + high) / 2, rising: true, in: samples)
            guard high - low > 1e-6, edges.count > 1, let start = edges.first, let end = edges.last else {
                return nil
            }
            return Double(edges.count - 1) / (end - start)
        case .dutyCycle:
            let middle = (low + high) / 2
            let rises = crossings(of: middle, rising: true, in: samples)
            let falls = crossings(of: middle, rising: false, in: samples)
            guard high - low > 1e-6, rises.count > 1 else {
                return nil
            }
            var above = 0.0
            var total = 0.0
            for (start, end) in zip(rises, rises.dropFirst()) {
                guard let fall = falls.first(where: { $0 > start && $0 < end }) else {
                    continue
                }
                above += fall - start
                total += end - start
            }
            return total > 0 ? above / total : nil
        }
    }

    /// The interpolated times at which the waveform passes `level`.
    private static func crossings(of level: Double, rising: Bool, in samples: [WaveformSample]) -> [Double] {
        zip(samples, samples.dropFirst()).compactMap { a, b in
            let passes = rising ? a.value < level && b.value >= level : a.value > level && b.value <= level
            guard passes else {
                return nil
            }
            return a.time + (b.time - a.time) * (level - a.value) / (b.value - a.value)
        }
    }

    public static func measure(_ measurement: ACMeasurement, in points: [FrequencyPoint]) -> Double? {
        guard let peak = points.map(\.gainDB).max() else {
            return nil
        }

        /// The value of `y` where the gain falls through `level`, interpolated on a log frequency axis.
        func crossing(_ level: Double, _ y: (FrequencyPoint) -> Double) -> Double? {
            for (a, b) in zip(points, points.dropFirst()) where a.gainDB >= level && b.gainDB < level {
                let fraction = (a.gainDB - level) / (a.gainDB - b.gainDB)
                return y(a) + (y(b) - y(a)) * fraction
            }
            return nil
        }

        switch measurement {
        case .passbandGainDB:
            return peak
        case .cutoffHz:
            return crossing(peak - 10 * log10(2.0)) { log10($0.frequencyHz) }.map { pow(10, $0) }
        case .gainDB(let frequency):
            return points.min { abs(log10($0.frequencyHz / frequency)) < abs(log10($1.frequencyHz / frequency)) }?.gainDB
        case .phaseMarginDegrees:
            guard let phase = crossing(0, { $0.phaseDegrees }) else {
                return nil
            }
            var margin = 180 + phase
            while margin > 180 {
                margin -= 360
            }
            return margin
        }
    }
}
