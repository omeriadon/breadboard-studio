import Foundation
import Testing
import CircuitCore
@testable import CircuitEngine

/// Compares the engine with results ngspice computed for the same circuits.
///
/// The reference values live in `Fixtures/spice/reference.json`. Regenerate them after changing a case with
/// `SPICE_EXPORT=/tmp/netlists swift test --filter SpiceCrossCheck`, then
/// `python3 Tests/CircuitEngineTests/Fixtures/spice/generate.py /tmp/netlists`.
@Suite struct SpiceCrossCheckTests {
    private struct Reference: Decodable {
        /// Time or frequency of each row; empty for an operating point.
        var x: [Double]
        /// One series per probe, in the case's order. AC rows are dB.
        var values: [[Double]]
    }

    private static let references: [String: Reference] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/spice/reference.json")
        guard let data = try? Data(contentsOf: url) else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: Reference].self, from: data)) ?? [:]
    }()

    /// Mean period between rising crossings of the mid level, and the extremes, over the second half.
    private static func shape(_ times: [Double], _ values: [Double]) -> (period: Double, high: Double, low: Double) {
        let half = times.count / 2
        let high = values[half...].max() ?? 0
        let low = values[half...].min() ?? 0
        let middle = (high + low) / 2
        var crossings: [Double] = []
        for i in max(half, 1)..<values.count where values[i - 1] < middle && values[i] >= middle {
            let fraction = (middle - values[i - 1]) / (values[i] - values[i - 1])
            crossings.append(times[i - 1] + fraction * (times[i] - times[i - 1]))
        }
        guard crossings.count > 1 else {
            return (0, high, low)
        }
        return ((crossings.last! - crossings[0]) / Double(crossings.count - 1), high, low)
    }

    @Test func exportNetlists() throws {
        guard let folder = ProcessInfo.processInfo.environment["SPICE_EXPORT"] else {
            return
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var index: [[String: Any]] = []
        for (number, item) in SpiceCase.all.enumerated() {
            var entry: [String: Any] = ["name": item.name, "probes": item.probes, "file": "\(number).cir"]
            switch item.analysis {
            case .operatingPoint:
                entry["kind"] = "op"
            case let .transient(stop, frames):
                entry["kind"] = "tran"
                entry["stop"] = stop
                entry["frames"] = frames
            case let .oscillator(stop, frames):
                entry["kind"] = "tran"
                entry["stop"] = stop
                entry["frames"] = frames
            case let .ac(start, stop, perDecade):
                entry["kind"] = "ac"
                entry["start"] = start
                entry["stop"] = stop
                entry["perDecade"] = perDecade
            }
            index.append(entry)
            let netlist = "* \(item.name)\n" + item.bench().lines.joined(separator: "\n") + "\n"
            try netlist.write(toFile: "\(folder)/\(number).cir", atomically: true, encoding: .utf8)
        }
        let data = try JSONSerialization.data(withJSONObject: index)
        try data.write(to: URL(fileURLWithPath: "\(folder)/index.json"))
    }

    @Test(arguments: SpiceCase.all)
    func matchesNgspice(_ item: SpiceCase) throws {
        if ProcessInfo.processInfo.environment["SPICE_EXPORT"] != nil {
            return
        }
        let reference = try #require(Self.references[item.name], "No ngspice reference for \(item.name)")
        let bench = item.bench()
        let document = bench.document()
        var worst = 0.0
        var where_ = ""

        func check(_ actual: Double, _ expected: Double, allowed: Double, _ label: @autoclosure () -> String) {
            let ratio = abs(actual - expected) / allowed
            if !(ratio <= worst) {
                worst = ratio
                where_ = "\(label()): app \(actual), ngspice \(expected), allowed ±\(allowed)"
            }
        }

        switch item.analysis {
        case .operatingPoint:
            let snapshot = CircuitSimulator().solveDC(document: document)
            #expect(snapshot.isConverged)
            for (probe, series) in zip(item.probes, reference.values) {
                // 0.2 % of the value, with a floor for nodes near zero.
                let allowed = max(abs(series[0]) * 0.002, series[0] == 0 || abs(series[0]) > 1e-3 ? 0.002 : 1e-6)
                check(bench.voltage(probe, in: snapshot), series[0], allowed: allowed, probe)
            }
        case let .transient(stop, frames):
            let simulator = CircuitSimulator()
            // 2 % of the swing of each trace.
            let allowed = reference.values.map { max((($0.max() ?? 0) - ($0.min() ?? 0)) * 0.02, 0.01) }
            var converged = true
            for frame in 0..<frames {
                let snapshot = simulator.step(document: document, dt: stop / Double(frames))
                converged = converged && snapshot.isConverged
                let time = stop * Double(frame + 1) / Double(frames)
                for (p, probe) in item.probes.enumerated() {
                    let actual = bench.voltage(probe, in: snapshot)
                    // The closest ngspice value within a thousandth of the run, so an edge landing
                    // on a sample does not count as an error.
                    let window = stop / 1_000
                    var expected = 0.0
                    var distance = Double.infinity
                    for (i, t) in reference.x.enumerated() where abs(t - time) <= window {
                        if abs(reference.values[p][i] - actual) < distance {
                            distance = abs(reference.values[p][i] - actual)
                            expected = reference.values[p][i]
                        }
                    }
                    check(actual, expected, allowed: allowed[p], "\(probe) at \(time) s")
                }
            }
            #expect(converged)
        case let .oscillator(stop, frames):
            let simulator = CircuitSimulator()
            var times: [Double] = []
            var traces = [[Double]](repeating: [], count: item.probes.count)
            var converged = true
            for frame in 0..<frames {
                let snapshot = simulator.step(document: document, dt: stop / Double(frames))
                converged = converged && snapshot.isConverged
                times.append(stop * Double(frame + 1) / Double(frames))
                for (p, probe) in item.probes.enumerated() {
                    traces[p].append(bench.voltage(probe, in: snapshot))
                }
            }
            #expect(converged)
            for (p, probe) in item.probes.enumerated() {
                let expected = Self.shape(reference.x, reference.values[p])
                let actual = Self.shape(times, traces[p])
                check(actual.period, expected.period, allowed: expected.period * 0.03, "\(probe) period")
                check(actual.high, expected.high, allowed: 0.2, "\(probe) high level")
                check(actual.low, expected.low, allowed: 0.2, "\(probe) low level")
            }
        case let .ac(start, stop, perDecade):
            let source = try #require(bench.acSourceID)
            for (probe, series) in zip(item.probes, reference.values) {
                let (id, pin) = bench.probe(probe)
                let points = CircuitAnalyzer.frequencyResponse(
                    document: document, sourceComponentID: source, startHz: start, endHz: stop,
                    pointsPerDecade: perDecade, probe: .pin(componentID: id, pinID: pin), catalog: .shared
                )
                #expect(points.count == series.count)
                for (point, expected) in zip(points, series) {
                    check(point.gainDB, expected, allowed: 0.2, "\(probe) at \(point.frequencyHz) Hz")
                }
            }
        }
        #expect(worst <= 1, "\(where_)")
    }

    @Test func opAmpReportsSupplyAndInputRangeProblems() {
        func warnings(vcc: Double, vee: Double, input: Double) -> [String] {
            var bench = SpiceBench()
            bench.source("p", "0", vcc)
            bench.source("n", "0", vee)
            bench.source("in", "0", input)
            bench.resistor("out", "0", 10_000)
            let op = bench.part("op_amp", ["inPos": "in", "inNeg": "out", "out": "out", "vcc": "p", "vee": "n"])
            let snapshot = CircuitSimulator().solveDC(document: bench.document())
            #expect(snapshot.isConverged)
            return snapshot.diagnostics
                .filter { $0.componentID == op.id && $0.severity == .warning }
                .map(\.message)
        }

        #expect(warnings(vcc: 15, vee: -15, input: 1).isEmpty)
        #expect(warnings(vcc: 25, vee: -25, input: 0).contains { $0.contains("±22 V") })
        #expect(warnings(vcc: 5, vee: 0, input: 2.5).contains { $0.contains("±10 V") })
        #expect(warnings(vcc: -12, vee: 12, input: 0).contains { $0.contains("reversed") })
        #expect(warnings(vcc: 15, vee: -15, input: 14).contains { $0.contains("within 2 V") })
    }

    /// The clipping point moves with the load current, which on a low supply once made this never settle.
    @Test(arguments: [1.0, 1.5, 2.5, 3.5, 4.0])
    func followerSettlesOnASingleFiveVoltSupply(input: Double) {
        var bench = SpiceBench()
        bench.source("p", "0", 5)
        bench.source("in", "0", input)
        bench.resistor("out", "0", 10_000)
        _ = bench.part("op_amp", ["inPos": "in", "inNeg": "out", "out": "out", "vcc": "p", "vee": "0"])
        let snapshot = CircuitSimulator().solveDC(document: bench.document())
        #expect(snapshot.isConverged)
        #expect(abs(bench.voltage("out", in: snapshot) - input) < 1e-3)
    }

    /// Supply, supply, input and the output expected. The last two have too little or reversed supply.
    private static let followers: [(Double, Double, Double, Double)] = [
        (5, 0, 2.5, 2.5),
        (5, 0, 0.5, 0.7159663),
        (5, 0, 4.5, 4.1879168),
        (1, 0, 0.5, 0.4903884),
        (-12, 12, 5, 0)
    ]

    @Test(arguments: followers)
    func opAmpUnityFollowerConvergesAcrossSupplyRanges(vcc: Double, vee: Double, input: Double, expected: Double) {
        var bench = SpiceBench()
        bench.source("p", "0", vcc)
        bench.source("n", "0", vee)
        bench.source("in", "0", input)
        bench.resistor("out", "0", 10_000)
        bench.part("op_amp", ["inPos": "in", "inNeg": "out", "out": "out", "vcc": "p", "vee": "n"])
        let snapshot = CircuitSimulator().solveDC(document: bench.document())
        #expect(snapshot.isConverged)
        let out = bench.voltage("out", in: snapshot)
        #expect(abs(out - expected) < 1e-3, "vcc=\(vcc), vee=\(vee), in=\(input): got \(out), expected \(expected)")
    }

    @Test func timer555ReportsOutOfRangeAndReversedSupply() {
        func warnings(supply: Double) -> [String] {
            var bench = SpiceBench()
            bench.source("vcc", "0", supply)
            let timer = bench.part("timer_555", ["vcc": "vcc", "rst": "vcc", "gnd": "0", "trig": "0", "thr": "0", "out": "out"])
            bench.resistor("out", "0", 10_000)
            let snapshot = CircuitSimulator().solveDC(document: bench.document())
            #expect(snapshot.isConverged)
            return snapshot.diagnostics
                .filter { $0.componentID == timer.id && $0.severity == .warning }
                .map(\.message)
        }

        #expect(warnings(supply: 9).isEmpty)
        #expect(warnings(supply: 3).contains { $0.contains("4.5 V to 16 V") })
        #expect(warnings(supply: 20).contains { $0.contains("4.5 V to 16 V") })
        #expect(warnings(supply: -5).contains { $0.contains("reversed") })
    }

    @Test func mosfetReportsGateVoltagePastItsRating() {
        func warnings(pChannel: Bool, gate: Double) -> [String] {
            var bench = SpiceBench()
            bench.source("vdd", "0", pChannel ? -5 : 5)
            bench.source("g", "0", gate)
            bench.resistor("vdd", "d", 1_000)
            let mos = bench.part(pChannel ? "p_mosfet" : "n_mosfet", ["drain": "d", "gate": "g", "source": "0"])
            let snapshot = CircuitSimulator().solveDC(document: bench.document())
            #expect(snapshot.isConverged)
            return snapshot.diagnostics
                .filter { $0.componentID == mos.id && $0.severity == .warning }
                .map(\.message)
        }

        #expect(warnings(pChannel: false, gate: 5).isEmpty)
        #expect(warnings(pChannel: false, gate: 25).contains { $0.contains("20 V") })
        #expect(warnings(pChannel: true, gate: -5).isEmpty)
        #expect(warnings(pChannel: true, gate: -25).contains { $0.contains("20 V") })
    }
}
