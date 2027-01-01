import Foundation

/// The simulation speed as a continuous value that scrolling moves through on a logarithmic scale.
public struct SimulationSpeed: Sendable {
    public static let range: ClosedRange<Double> = 0.05...10

    /// The unrounded position, so slow scrolling is not lost to rounding.
    private var position: Double
    public private(set) var value: Double

    public init(_ value: Double) {
        let clamped = Self.clamped(value)
        position = log(clamped)
        self.value = clamped
    }

    public struct Step: Equatable, Sendable {
        /// The shown value changed.
        public let changed: Bool
        /// The scroll has just run into an end of the range.
        public let reachedLimit: Bool
    }

    /// Moves by `points` of scrolling; positive is faster. Every 100 points roughly doubles the speed.
    public mutating func scroll(points: Double) -> Step {
        let lower = log(Self.range.lowerBound)
        let upper = log(Self.range.upperBound)
        let previous = position
        position = min(upper, max(lower, position + points * log(2) / 100))
        let reachedLimit = position != previous && (position == lower || position == upper)
        let next = Self.rounded(exp(position))
        defer { value = next }
        return Step(changed: next != value, reachedLimit: reachedLimit)
    }

    /// Finer steps for slow speeds, where a hundredth matters.
    public static func rounded(_ value: Double) -> Double {
        let step: Double = value < 1 ? 0.01 : value < 3 ? 0.05 : 0.1
        return clamped((value / step).rounded() * step)
    }

    public static func clamped(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    public static func label(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}
