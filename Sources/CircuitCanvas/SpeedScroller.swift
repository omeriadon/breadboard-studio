import CircuitCore
import Foundation

/// Carries a scroll across many small events and ticks once for each value it passes.
@MainActor
public final class SpeedScroller {
    private var current: SimulationSpeed?

    public init() {}

    /// The speed after `points` of scrolling from `speed`; positive points are faster.
    public func scroll(points: Double, from speed: Double, hapticsEnabled: Bool) -> Double {
        // A preset or a loaded setting moves the speed without scrolling, so start again from it.
        var next = current.flatMap { $0.value == speed ? $0 : nil } ?? SimulationSpeed(speed)
        let result = next.scroll(points: points)
        current = next
        if hapticsEnabled {
            if result.reachedLimit {
                Haptics.play(.limit)
            } else if result.changed {
                Haptics.play(.valueTick)
            }
        }
        return next.value
    }
}
