import Foundation
import CircuitCore

/// The point in a circuit an analysis reads.
public enum AnalysisProbe: Hashable, Codable, Sendable {
    /// The voltage across a part, from its first pin to its second.
    case component(UUID)
    /// The voltage of one pin against ground.
    case pin(componentID: UUID, pinID: String)
    /// The voltage of the net carrying a net label of this name.
    case net(String)

    /// Reads the probe from a solved snapshot, or `nil` if it names nothing in the document.
    func voltage(in snapshot: SimulationSnapshot, document: CircuitDocument) -> Double? {
        switch self {
        case .component(let id):
            return snapshot.componentTelemetry[id]?.voltageDrop
        case .pin(let componentID, let pinID):
            return snapshot.componentTelemetry[componentID]?.pinVoltages[pinID]
        case .net(let name):
            let wanted = NetLabel(name: name, position: .zero)
            if wanted.isGround {
                return 0
            }
            guard let label = document.netLabels.first(where: { $0.netName == wanted.netName }) else {
                return nil
            }
            return snapshot.nodeVoltages[label.position]
        }
    }
}

/// What a sweep or Monte Carlo run solves for each set of values.
public enum SweepAnalysis: Equatable, Sendable {
    case dc
    case transient(duration: Double, timeStep: Double)
    case ac(sourceComponentID: UUID, startHz: Double, endHz: Double, pointsPerDecade: Int)
}

public struct SweepPoint: Equatable, Sendable {
    /// Seconds for a transient, hertz for AC and 0 for DC.
    public var x: Double
    /// Volts for DC and transient, decibels for AC.
    public var y: Double
    /// Degrees, for AC only.
    public var phaseDegrees: Double?
}

public struct SweepCurve: Equatable, Sendable {
    /// The property value this curve was solved with.
    public var value: Double
    public var points: [SweepPoint]
}

public struct ParametricSweepResult: Equatable, Sendable {
    public var componentID: UUID
    public var propertyKey: String
    public var curves: [SweepCurve]
}

public struct MonteCarloResult: Equatable, Sendable {
    /// One reading per trial, in trial order.
    public var samples: [Double]

    public var min: Double { samples.min() ?? 0 }
    public var max: Double { samples.max() ?? 0 }

    public var mean: Double {
        samples.isEmpty ? 0 : samples.reduce(0, +) / Double(samples.count)
    }

    /// Sample standard deviation.
    public var stdDev: Double {
        guard samples.count > 1 else {
            return 0
        }
        let centre = mean
        let squares = samples.reduce(0) { $0 + ($1 - centre) * ($1 - centre) }
        return (squares / Double(samples.count - 1)).squareRoot()
    }

    /// The value below which `percent` of the trials fall, interpolated between samples.
    public func percentile(_ percent: Double) -> Double {
        let sorted = samples.sorted()
        guard let first = sorted.first else {
            return 0
        }
        let position = Swift.min(Swift.max(percent, 0), 100) / 100 * Double(sorted.count - 1)
        let low = Int(position)
        guard low + 1 < sorted.count else {
            return sorted[sorted.count - 1]
        }
        return low < 0 ? first : sorted[low] + (position - Double(low)) * (sorted[low + 1] - sorted[low])
    }
}

/// SplitMix64: a small generator whose sequence depends only on its seed.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension CircuitAnalyzer {
    private static let maximumSamples = 200_000

    /// Fractional tolerance applied by default, by simulation model.
    private static let defaultTolerances: [String: (key: String, tolerance: Double)] = [
        "resistor": ("resistance", 0.05),
        "potentiometer": ("resistance", 0.05),
        "capacitor": ("capacitance", 0.10),
        "inductor": ("inductance", 0.10)
    ]

    /// Solves the analysis once for every value of one numeric property. The document is not changed.
    public static func runParametricSweep(
        document: CircuitDocument,
        componentID: UUID,
        propertyKey: String,
        values: [Double],
        analysis: SweepAnalysis,
        probe: AnalysisProbe,
        catalog: ComponentCatalog = .shared
    ) -> ParametricSweepResult {
        var result = ParametricSweepResult(componentID: componentID, propertyKey: propertyKey, curves: [])
        guard let index = document.components.firstIndex(where: { $0.id == componentID }) else {
            return result
        }
        var swept = document
        for value in values {
            swept.components[index].properties[propertyKey] = .double(value)
            let points = solve(analysis, document: swept, probe: probe, catalog: catalog)
            result.curves.append(SweepCurve(value: value, points: points))
        }
        return result
    }

    /// Runs `trials` copies of the circuit with every resistor, capacitor and inductor drawn
    /// uniformly from within its tolerance. The same seed always gives the same result.
    ///
    /// `tolerances` overrides the fraction for single components (0 holds a part at its value).
    /// A transient run reads the last sample. Returns `nil` for an AC analysis, no trials or a
    /// probe that reads nothing.
    public static func runMonteCarlo(
        document: CircuitDocument,
        trials: Int,
        probe: AnalysisProbe,
        analysis: SweepAnalysis = .dc,
        tolerances: [UUID: Double] = [:],
        seed: UInt64 = 1,
        catalog: ComponentCatalog = .shared
    ) -> MonteCarloResult? {
        if case .ac = analysis {
            return nil
        }
        guard trials > 0 else {
            return nil
        }
        var varied: [(index: Int, key: String, nominal: Double, tolerance: Double)] = []
        for (index, component) in document.components.enumerated() {
            guard let descriptor = document.descriptor(for: component.typeID, catalog: catalog),
                  let entry = defaultTolerances[descriptor.simulationModelID],
                  let nominal = component.properties[entry.key]?.doubleValue
                    ?? descriptor.defaultPropertyMap[entry.key]?.doubleValue else {
                continue
            }
            let tolerance = tolerances[component.id] ?? entry.tolerance
            if tolerance > 0 {
                varied.append((index, entry.key, nominal, tolerance))
            }
        }

        var generator = SeededGenerator(seed: seed)
        var trial = document
        var samples: [Double] = []
        for _ in 0..<trials {
            for part in varied {
                let scale = 1 + Double.random(in: -part.tolerance...part.tolerance, using: &generator)
                trial.components[part.index].properties[part.key] = .double(part.nominal * scale)
            }
            guard let reading = solve(analysis, document: trial, probe: probe, catalog: catalog).last?.y else {
                return nil
            }
            samples.append(reading)
        }
        return MonteCarloResult(samples: samples)
    }

    private static func solve(
        _ analysis: SweepAnalysis,
        document: CircuitDocument,
        probe: AnalysisProbe,
        catalog: ComponentCatalog
    ) -> [SweepPoint] {
        switch analysis {
        case .dc:
            let snapshot = CircuitSimulator().solveDC(document: document, catalog: catalog)
            guard let voltage = probe.voltage(in: snapshot, document: document) else {
                return []
            }
            return [SweepPoint(x: 0, y: voltage)]
        case .transient(let duration, let timeStep):
            guard duration > 0, timeStep > 0, duration / timeStep <= Double(maximumSamples) else {
                return []
            }
            let simulator = CircuitSimulator()
            let count = max(Int((duration / timeStep).rounded()), 1)
            var points: [SweepPoint] = []
            for step in 1...count {
                let snapshot = simulator.step(document: document, dt: timeStep, catalog: catalog)
                guard let voltage = probe.voltage(in: snapshot, document: document) else {
                    return []
                }
                points.append(SweepPoint(x: Double(step) * timeStep, y: voltage))
            }
            return points
        case .ac(let source, let startHz, let endHz, let pointsPerDecade):
            let response = frequencyResponse(
                document: document,
                sourceComponentID: source,
                startHz: startHz,
                endHz: endHz,
                pointsPerDecade: pointsPerDecade,
                probe: probe,
                catalog: catalog
            )
            return response.map { SweepPoint(x: $0.frequencyHz, y: $0.gainDB, phaseDegrees: $0.phaseDegrees) }
        }
    }
}
