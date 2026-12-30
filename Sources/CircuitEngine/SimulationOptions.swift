import Foundation

/// How capacitors and inductors are integrated through time.
public enum IntegrationMethod: String, Sendable, CaseIterable {
    /// Second order, preserves the energy of LC circuits. The first step after a discontinuity
    /// always uses backward Euler.
    case trapezoidal
    /// First order, numerically damped.
    case backwardEuler
}

/// Transient solver settings.
public struct SimulationOptions: Sendable, Equatable {
    public var integration: IntegrationMethod
    /// Splits each step into smaller ones at source edges, events and fast changes.
    public var isAdaptive: Bool
    /// Upper bound on substeps per call to `step`, so a very fast signal cannot stall the caller.
    public var maximumSubsteps: Int
    /// Air temperature around the parts, in °C.
    public var ambientTemperatureC: Double

    public init(
        integration: IntegrationMethod = .trapezoidal,
        isAdaptive: Bool = true,
        maximumSubsteps: Int = 2_000,
        ambientTemperatureC: Double = 25
    ) {
        self.integration = integration
        self.isAdaptive = isAdaptive
        self.maximumSubsteps = maximumSubsteps
        self.ambientTemperatureC = ambientTemperatureC
    }
}

/// Edges of a square wave that is high for the first `duty` of every period.
enum PeriodicEdges {
    static func next(after time: Double, frequency: Double, duty: Double) -> Double {
        let period = 1 / frequency
        let cycle = floor(time / period)
        for candidate in [cycle + duty, cycle + 1, cycle + 1 + duty] where candidate * period > time + 1e-12 {
            return candidate * period
        }
        return (cycle + 2) * period
    }
}
