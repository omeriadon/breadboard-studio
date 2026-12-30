import Foundation

/// Which way a signal must cross the trigger level.
public enum TriggerEdge: String, CaseIterable, Sendable, Hashable {
    case rising
    case falling
}

/// Measurements of one scope trace.
public struct TraceStats: Equatable, Sendable {
    /// Time-weighted mean. Taken over whole periods when the signal is periodic.
    public var average: Double
    /// Time-weighted root mean square, over the same span as `average`.
    public var rms: Double
    public var minimum: Double
    public var maximum: Double
    public var peakToPeak: Double { maximum - minimum }
    /// `nil` with fewer than one whole period in the trace.
    public var frequencyHz: Double?
    /// Fraction of each period spent above the midpoint, 0 to 1; `nil` with no whole period.
    public var dutyCycle: Double?
}

/// Two time cursors on one trace.
public struct CursorMeasurement: Equatable, Sendable {
    public var timeA: Double
    public var timeB: Double
    public var valueA: Double?
    public var valueB: Double?

    /// `B − A`, negative when B is left of A.
    public var deltaTime: Double { timeB - timeA }
    /// `1 / |Δt|`, or `nil` when the cursors coincide.
    public var inverseDeltaHz: Double? { abs(deltaTime) > 0 ? 1 / abs(deltaTime) : nil }
    public var deltaValue: Double? {
        guard let valueA, let valueB else { return nil }
        return valueB - valueA
    }
}

/// The part of a trace a triggered scope shows.
public struct TriggerWindow: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var triggerTime: Double
}

/// Pure measurements over time-ordered samples, linear between neighbours.
public enum OscilloscopeMath {
    /// The interpolated value at `time`, or `nil` outside the trace.
    public static func value(at time: Double, in samples: [ProbeSample]) -> Double? {
        guard let first = samples.first, let last = samples.last,
              time >= first.time, time <= last.time else { return nil }
        var low = 0
        var high = samples.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if samples[middle].time <= time { low = middle } else { high = middle }
        }
        let a = samples[low], b = samples[high]
        guard b.time > a.time else { return b.value }
        return a.value + (b.value - a.value) * (time - a.time) / (b.time - a.time)
    }

    /// Interpolated times at which the trace crosses `level` in the direction of `edge`.
    ///
    /// The signal must first move `hysteresis` beyond the level on the starting side, so noise
    /// around the level counts once.
    public static func crossings(
        in samples: [ProbeSample],
        level: Double,
        edge: TriggerEdge,
        hysteresis: Double = 0
    ) -> [Double] {
        let sign: Double = edge == .rising ? 1 : -1
        var result: [Double] = []
        var isArmed = false
        var previous: ProbeSample?
        for sample in samples {
            let offset = sign * (sample.value - level)
            if isArmed, offset >= 0, let previous {
                let before = sign * (previous.value - level)
                let fraction = offset > before ? -before / (offset - before) : 0
                result.append(previous.time + (sample.time - previous.time) * min(max(fraction, 0), 1))
                isArmed = false
            } else if offset < -hysteresis {
                isArmed = true
            }
            previous = sample
        }
        return result
    }

    /// The newest window of `width` seconds with a crossing `preTrigger` of the way across it,
    /// or `nil` when no crossing has a whole window of samples around it.
    public static func triggerWindow(
        in samples: [ProbeSample],
        level: Double,
        edge: TriggerEdge,
        width: Double,
        preTrigger: Double = 0.2
    ) -> TriggerWindow? {
        guard width > 0, let first = samples.first, let last = samples.last else { return nil }
        let values = samples.map(\.value)
        let swing = (values.max() ?? 0) - (values.min() ?? 0)
        let times = crossings(in: samples, level: level, edge: edge, hysteresis: swing * 0.02)
        for time in times.reversed() {
            let start = time - width * preTrigger
            if start >= first.time, start + width <= last.time {
                return TriggerWindow(start: start, end: start + width, triggerTime: time)
            }
        }
        return nil
    }

    public static func cursors(timeA: Double, timeB: Double, in samples: [ProbeSample]) -> CursorMeasurement {
        CursorMeasurement(
            timeA: timeA, timeB: timeB,
            valueA: value(at: timeA, in: samples), valueB: value(at: timeB, in: samples)
        )
    }

    public static func stats(_ samples: [ProbeSample]) -> TraceStats? {
        guard let first = samples.first else { return nil }
        var low = first.value
        var high = first.value
        for sample in samples {
            low = min(low, sample.value)
            high = max(high, sample.value)
        }

        let middle = (low + high) / 2
        let swing = high - low
        let rising = swing > 1e-9 ? crossings(in: samples, level: middle, edge: .rising, hysteresis: swing * 0.05) : []
        var from = first.time
        var to = samples[samples.count - 1].time
        var frequency: Double?
        if rising.count >= 2, let start = rising.first, let end = rising.last, end > start {
            from = start
            to = end
            frequency = Double(rising.count - 1) / (end - start)
        }

        var total = 0.0
        var sum = 0.0
        var squares = 0.0
        var above = 0.0
        for (a, b) in zip(samples, samples.dropFirst()) {
            let start = max(a.time, from)
            let end = min(b.time, to)
            guard end > start, b.time > a.time else { continue }
            let slope = (b.value - a.value) / (b.time - a.time)
            let u = a.value + slope * (start - a.time)
            let v = a.value + slope * (end - a.time)
            let duration = end - start
            total += duration
            sum += (u + v) / 2 * duration
            squares += (u * u + v * v) / 2 * duration
            if u >= middle && v >= middle {
                above += duration
            } else if u >= middle || v >= middle {
                above += duration * (max(u, v) - middle) / abs(v - u)
            }
        }

        return TraceStats(
            average: total > 0 ? sum / total : first.value,
            rms: total > 0 ? (squares / total).squareRoot() : abs(first.value),
            minimum: low,
            maximum: high,
            frequencyHz: frequency,
            dutyCycle: frequency != nil && total > 0 ? above / total : nil
        )
    }
}
