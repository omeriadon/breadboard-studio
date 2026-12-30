import Foundation
import CircuitCore

public struct LabObjectiveResult: Identifiable, Sendable {
    public var id: String { objective.id }
    public var objective: LabObjective
    public var passed: Bool
    /// `nil` when there is nothing to measure yet.
    public var measured: Double?
    public var measuredText: String
    public var targetText: String
}

public struct LabReport: Sendable {
    public var labID: String
    public var results: [LabObjectiveResult]

    public var completionPercent: Double {
        results.isEmpty ? 0 : 100 * Double(results.filter(\.passed).count) / Double(results.count)
    }

    public var isComplete: Bool {
        !results.isEmpty && results.allSatisfy(\.passed)
    }
}

/// Grades a circuit against a lab. Instantaneous readings come from the live snapshot;
/// behaviour over time or frequency is re-simulated without touching the document.
public enum LabVerifier {
    public static func evaluate(
        lab: CircuitLab,
        document: CircuitDocument,
        snapshot: SimulationSnapshot,
        catalog: ComponentCatalog = .shared
    ) -> LabReport {
        var grader = Grader(document: document, snapshot: snapshot, catalog: catalog)
        return LabReport(labID: lab.id, results: lab.objectives.map { grader.grade($0) })
    }
}

private struct Verdict {
    var passed: Bool
    var measured: Double?
    var measuredText: String
    var targetText: String
}

private struct OutputTrace {
    var minimum: Double
    var maximum: Double
    var mean: Double
    var loadCurrent: Double
}

private struct ChaserTrace {
    var sequenced: Int
    var mostAtOnce: Int
    var peakCurrent: Double
}

private struct Grader {
    let document: CircuitDocument
    let snapshot: SimulationSnapshot
    let catalog: ComponentCatalog
    private var rectifier: OutputTrace??
    private var chaser: ChaserTrace??

    init(document: CircuitDocument, snapshot: SimulationSnapshot, catalog: ComponentCatalog) {
        self.document = document
        self.snapshot = snapshot
        self.catalog = catalog
    }

    // MARK: - Helpers

    private func parts(model: String) -> [ComponentInstance] {
        document.components
            .filter { document.descriptor(for: $0.typeID, catalog: catalog)?.simulationModelID == model }
            .sorted { $0.label < $1.label }
    }

    private var outputMeter: ComponentInstance? {
        let meters = parts(model: "voltmeter")
        return meters.first { $0.label == "VOUT" } ?? meters.first
    }

    private func reading(_ component: ComponentInstance) -> ComponentTelemetry {
        snapshot.componentTelemetry[component.id] ?? ComponentTelemetry()
    }

    private func current(_ value: Double) -> String {
        EngineeringFormatter.format(value, unit: "A", precision: 1)
    }

    private func volts(_ value: Double) -> String {
        EngineeringFormatter.format(value, unit: "V")
    }

    private func verdict(_ passed: Bool, _ measured: Double?, _ measuredText: String, _ targetText: String) -> Verdict {
        Verdict(passed: passed, measured: measured, measuredText: measuredText, targetText: targetText)
    }

    private func yesNo(_ passed: Bool, _ target: String) -> Verdict {
        verdict(passed, nil, passed ? "Yes" : "No", target)
    }

    private func closingSwitches(_ closed: Bool) -> CircuitDocument {
        var copy = document
        for index in copy.components.indices where copy.components[index].typeID == "switch_spst" {
            copy.components[index].properties["closed"] = .bool(closed)
        }
        return copy
    }

    /// Currents and collector-emitter voltage of the first NPN transistor at DC.
    private func transistor(switchesClosed: Bool) -> (collector: Double, base: Double, vce: Double)? {
        guard let part = parts(model: "npn_bjt").first,
              let point = CircuitSimulator.operatingPoint(document: closingSwitches(switchesClosed), catalog: catalog),
              let element = point.elements.first(where: { $0.flat.instance.id == part.id }) else {
            return nil
        }
        let context = element.context
        return (context.pinCurrent("collector"), context.pinCurrent("base"), context.voltage("collector", "emitter"))
    }

    // MARK: - Grading

    mutating func grade(_ objective: LabObjective) -> LabObjectiveResult {
        let result = judge(objective.check)
        return LabObjectiveResult(
            objective: objective,
            passed: result.passed,
            measured: result.measured,
            measuredText: result.measuredText,
            targetText: result.targetText
        )
    }

    private mutating func judge(_ check: LabCheck) -> Verdict {
        switch check {
        case let .ledCurrent(minimum, maximum):
            let value = parts(model: "led").map { reading($0).current }.max()
            let passed = value.map { $0 >= minimum && $0 <= maximum } ?? false
            return verdict(passed, value, value.map(current) ?? "No LED", "\(current(minimum)) to \(current(maximum))")

        case .litWithoutWarnings:
            let lit = parts(model: "led").contains { reading($0).current > 0.001 }
            let problems = snapshot.diagnostics.filter { $0.severity != .info }
                + CircuitLinter.lint(document: document, snapshot: snapshot, catalog: catalog)
            let count = Set(problems.map(\.message)).count
            return verdict(lit && count == 0, Double(count), lit ? "\(count) warnings" : "LED is off", "Lit, 0 warnings")

        case let .onlySupply(target):
            let sources = document.components.filter { component in
                guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else {
                    return false
                }
                return descriptor.category == .boards
                    || SimulationStampRegistry.shared.model(for: descriptor.simulationModelID)?.isPowerSource == true
            }
            let value = sources.count == 1 ? sources[0].properties["voltage"]?.doubleValue : nil
            let passed = value.map { abs($0 - target) < 0.01 } ?? false
            return verdict(passed, value, value.map(volts) ?? "\(sources.count) sources", "One \(volts(target)) source")

        case let .meterVoltage(target, tolerance):
            let value = outputMeter.map { reading($0).voltageDrop }
            let passed = value.map { abs($0 - target) <= tolerance } ?? false
            return verdict(passed, value, value.map(volts) ?? "No meter", "\(volts(target)) ± \(volts(tolerance))")

        case let .resistorCount(minimum):
            let count = parts(model: "resistor").count
            return verdict(count >= minimum, Double(count), "\(count)", "At least \(minimum)")

        case let .contains(typeID):
            return yesNo(document.components.contains { $0.typeID == typeID }, "Present")

        case let .loadCurrent(target, tolerance, minimum):
            let value = parts(model: "resistor")
                .map { reading($0) }
                .filter { abs(abs($0.voltageDrop) - target) <= tolerance }
                .map { abs($0.current) }
                .max()
            return verdict((value ?? 0) >= minimum, value, value.map(current) ?? "No load", "At least \(current(minimum))")

        case let .collectorCurrent(minimum):
            let value = transistor(switchesClosed: true)?.collector
            return verdict((value ?? 0) > minimum, value, value.map(current) ?? "No transistor", "Over \(current(minimum))")

        case let .baseCurrent(maximum):
            let value = transistor(switchesClosed: true)?.base
            let passed = value.map { $0 > 0.000_001 && $0 < maximum } ?? false
            return verdict(passed, value, value.map(current) ?? "No transistor", "Under \(current(maximum))")

        case let .saturated(maximum):
            let state = transistor(switchesClosed: true)
            let passed = state.map { $0.collector > 0.001 && $0.vce < maximum } ?? false
            return verdict(passed, state?.vce, state.map { volts($0.vce) } ?? "No transistor", "Under \(volts(maximum))")

        case let .switchesOff(maximum):
            let on = transistor(switchesClosed: true)?.collector
            let off = transistor(switchesClosed: false)?.collector
            let passed = (on ?? 0) > 0.001 && abs(off ?? 1) <= maximum
            return verdict(passed, off, off.map(current) ?? "No transistor", "Under \(current(maximum)) when off")

        case let .cutoff(target, tolerance):
            let value = sweep()?.cutoffHz
            let passed = value.map { abs($0 - target) <= tolerance } ?? false
            let text = value.map { EngineeringFormatter.format($0, unit: "Hz", precision: 0) } ?? "No cutoff"
            return verdict(passed, value, text, "\(Int(target)) Hz ± \(Int(tolerance)) Hz")

        case let .rollsOff(around, decibels):
            var drop: Double?
            if let points = sweep()?.points,
               let low = points.first(where: { $0.frequencyHz >= around / 10 }),
               let high = points.first(where: { $0.frequencyHz >= around * 10 }),
               low.gainDB > -20 {
                drop = low.gainDB - high.gainDB
            }
            let text = drop.map { String(format: "%.1f dB", $0) } ?? "No signal"
            return verdict((drop ?? 0) >= decibels, drop, text, "At least \(Int(decibels)) dB")

        case let .chipPowered(typeID):
            let value = document.components
                .filter { $0.typeID == typeID }
                .map { (reading($0).pinVoltages["vcc"] ?? 0) - (reading($0).pinVoltages["gnd"] ?? 0) }
                .max()
            return verdict((value ?? 0) >= 4.5, value, value.map(volts) ?? "No chip", "At least 4.5 V")

        case let .probeDrivenBy(typeID):
            return yesNo(isProbeDriven(by: typeID), "Wired to an output")

        case .andTruthTable:
            let switches = parts(model: "switch_spst")
            let probes = parts(model: "logic_probe")
            var passed = false
            if switches.count == 2, let probe = probes.first,
               let table = CircuitAnalyzer.generateTruthTable(
                   document: document,
                   inputComponentIDs: switches.map(\.id),
                   outputProbeIDs: [probe.id],
                   catalog: catalog
               ) {
                passed = table.rows.map { $0.outputs[0] } == [false, false, false, true]
            }
            return yesNo(passed, "0, 0, 0, 1")

        case let .ledsSequence(minimum):
            let trace = runChaser()
            let passed = trace.map { $0.sequenced >= minimum && $0.mostAtOnce == 1 } ?? false
            let text = trace.map { "\($0.sequenced) LEDs, \($0.mostAtOnce) at once" } ?? "No clock"
            return verdict(passed, trace.map { Double($0.sequenced) }, text, "\(minimum) or more, 1 at once")

        case let .ledsProtected(maximum):
            let peak = runChaser()?.peakCurrent
            let passed = peak.map { $0 > 0.001 && $0 <= maximum } ?? false
            return verdict(passed, peak, peak.map(current) ?? "No clock", "At most \(current(maximum))")

        case .bridgeFromAC:
            return yesNo(isBridgeFedFromAC(), "AC into the bridge")

        case let .alwaysPositive(minimumMean):
            let trace = runRectifier()
            let passed = trace.map { $0.minimum > 0 && $0.mean >= minimumMean } ?? false
            return verdict(passed, trace?.mean, trace.map { "\(volts($0.mean)) average" } ?? "No output", "At least \(volts(minimumMean))")

        case let .ripple(maximum):
            let trace = runRectifier()
            let value = trace.map { $0.maximum - $0.minimum }
            let passed = trace.map { $0.mean > 1 && $0.maximum - $0.minimum <= maximum } ?? false
            return verdict(passed, value, value.map(volts) ?? "No output", "At most \(volts(maximum))")

        case let .loaded(minimum):
            let value = runRectifier()?.loadCurrent
            return verdict((value ?? 0) >= minimum, value, value.map(current) ?? "No load", "At least \(current(minimum))")
        }
    }

    // MARK: - Analyses

    private func sweep() -> FrequencySweepResult? {
        guard let source = parts(model: "function_generator").first, let meter = outputMeter else {
            return nil
        }
        return CircuitAnalyzer.runFrequencySweep(
            document: document,
            sourceComponentID: source.id,
            startHz: 10,
            endHz: 100_000,
            pointsPerDecade: 10,
            probeComponentID: meter.id,
            catalog: catalog
        )
    }

    private func netlist() -> Netlist {
        var builder = NetlistBuilder(document: document, catalog: catalog)
        return builder.build()
    }

    private func isProbeDriven(by typeID: String) -> Bool {
        let netlist = netlist()
        let outputs = Set(document.components.filter { $0.typeID == typeID }.flatMap { chip in
            (1...4).compactMap { netlist.net(chip.id, "\($0)y") }
        })
        return parts(model: "logic_probe").contains { probe in
            netlist.net(probe.id, "in").map(outputs.contains) ?? false
        }
    }

    private func isBridgeFedFromAC() -> Bool {
        let netlist = netlist()
        let generators = parts(model: "function_generator").filter {
            $0.doubleProperty("amplitude", default: 5) > abs($0.doubleProperty("dcOffset", default: 0))
        }
        // The generator may reach the bridge directly or through a transformer's secondary.
        var sources = generators.flatMap { [netlist.net($0.id, "pos"), netlist.net($0.id, "neg")] }
        for transformer in parts(model: "transformer") {
            let primary = [netlist.net(transformer.id, "p1"), netlist.net(transformer.id, "p2")]
            if primary.allSatisfy({ $0 != nil && sources.contains($0) }) {
                sources += [netlist.net(transformer.id, "s1"), netlist.net(transformer.id, "s2")]
            }
        }
        return parts(model: "bridge_rectifier").contains { bridge in
            let inputs = [netlist.net(bridge.id, "ac1"), netlist.net(bridge.id, "ac2")]
            return inputs[0] != inputs[1] && inputs.allSatisfy { $0 != nil && sources.contains($0) }
        }
    }

    /// Simulates eight mains cycles and measures VOUT over the last three.
    private mutating func runRectifier() -> OutputTrace? {
        if let cached = rectifier {
            return cached
        }
        var trace: OutputTrace?
        if let meter = outputMeter, let source = parts(model: "function_generator").first {
            let frequency = min(max(source.doubleProperty("frequency", default: 50), 10), 1_000)
            let stepsPerCycle = 80
            let dt = 1 / (frequency * Double(stepsPerCycle))
            let simulator = CircuitSimulator()
            var values: [Double] = []
            var load = 0.0
            let resistors = parts(model: "resistor")
            for step in 0..<(8 * stepsPerCycle) {
                let result = simulator.step(document: document, dt: dt, catalog: catalog)
                guard step >= 5 * stepsPerCycle else {
                    continue
                }
                values.append(result.componentTelemetry[meter.id]?.voltageDrop ?? 0)
                for resistor in resistors {
                    load = max(load, abs(result.componentTelemetry[resistor.id]?.current ?? 0))
                }
            }
            if let minimum = values.min(), let maximum = values.max() {
                let mean = values.reduce(0, +) / Double(values.count)
                trace = OutputTrace(minimum: minimum, maximum: maximum, mean: mean, loadCurrent: load)
            }
        }
        rectifier = trace
        return trace
    }

    /// Simulates twelve clock periods and watches which LEDs light.
    private mutating func runChaser() -> ChaserTrace? {
        if let cached = chaser {
            return cached
        }
        var trace: ChaserTrace?
        if let clock = parts(model: "clock_generator").first {
            let frequency = min(max(clock.doubleProperty("frequencyHz", default: 1), 0.1), 1_000)
            let dt = 1 / (frequency * 8)
            let simulator = CircuitSimulator()
            let leds = parts(model: "led")
            var seen: Set<UUID> = []
            var most = 0
            var peak = 0.0
            for _ in 0..<(12 * 8) {
                let result = simulator.step(document: document, dt: dt, catalog: catalog)
                var lit = 0
                for led in leds {
                    let value = result.componentTelemetry[led.id]?.current ?? 0
                    peak = max(peak, value)
                    if value > 0.001 {
                        lit += 1
                        seen.insert(led.id)
                    }
                }
                most = max(most, lit)
            }
            trace = ChaserTrace(sequenced: seen.count, mostAtOnce: most, peakCurrent: peak)
        }
        chaser = trace
        return trace
    }
}
