import Foundation
import CircuitCore

/// Figures from the manufacturers' datasheets for the parts the catalogue names.
///
/// Typical values are used where the datasheet gives them.
enum DatasheetLimits {
    /// Texas Instruments SLFS022I (NE555): typical `VOH` is 13.3 V at 15 V and 3.3 V at 5 V sourcing
    /// 100 mA, so 1.7 V below the supply, and 12.5 V sourcing 200 mA at 15 V. Typical `VOL` is 0.1 V
    /// at 10 mA, 0.4 V at 50 mA, 2 V at 100 mA and 2.5 V at 200 mA. The supply is 4.5 V to 16 V,
    /// 18 V absolute maximum. The drop at light load is not tabulated; about 1.2 V to 1.4 V is
    /// what its two-transistor output stage gives.
    enum NE555 {
        /// Volts below the supply against amps sourced.
        static let highDrop: [(v: Double, i: Double)] = [(0, 0), (1.2, 50e-6), (1.4, 0.005), (1.7, 0.1), (2.5, 0.2), (16, 0.25)]
        /// Output volts above ground against amps sunk.
        static let low: [(v: Double, i: Double)] = [(0, 0), (0.1, 0.01), (0.4, 0.05), (2.0, 0.1), (2.5, 0.2), (16, 0.25)]
        static let supply = 4.5...16.0
        static let outputCurrent = 0.2
    }

    /// Texas Instruments SNOSC25D (LM741) at ±15 V: typical swing ±14 V into 10 kΩ and ±13 V into
    /// 2 kΩ, 25 mA short-circuit current, ±13 V input range, 200 V/mV gain, ±10 V to ±22 V supplies.
    enum LM741 {
        /// With `saturatedResistance`, gives 1 V of headroom at 10 kΩ and 2 V at 2 kΩ.
        static let headroom = 0.73
        static let saturatedResistance = 196.0
        static let outputResistance = 75.0
        static let shortCircuitCurrent = 0.025
        /// How close to either supply an input may come.
        static let inputMargin = 2.0
        static let ratedSupplySpan = 20.0...44.0
        static let openLoopGain = 200_000.0
    }

    /// Breakdown voltages of a bipolar transistor's junctions.
    struct Bipolar {
        var collectorEmitter: Double
        var emitterBase: Double
        var collectorBase: Double

        /// 2N2222A: `V(BR)CEO` 40 V, `V(BR)EBO` 6 V, `V(BR)CBO` 75 V.
        static let npn2N2222 = Bipolar(collectorEmitter: 40, emitterBase: 6, collectorBase: 75)
        /// 2N3906: 40 V, 5 V, 40 V.
        static let pnp2N3906 = Bipolar(collectorEmitter: 40, emitterBase: 5, collectorBase: 40)
        /// TIP120: 60 V collector to emitter and collector to base, 5 V emitter to base.
        static let tip120 = Bipolar(collectorEmitter: 60, emitterBase: 5, collectorBase: 60)
    }

    /// The catalogue's MOSFETs carry no part number; they take the ratings of the usual small ones.
    enum MOSFET {
        /// onsemi 2N7000: 60 V drain to source, ±20 V gate to source.
        static let nChannelBreakdown = 60.0
        /// Diodes Inc. BS250P: −45 V drain to source, ±20 V gate to source.
        static let pChannelBreakdown = 45.0
        static let gateRating = 20.0
    }
}

extension StampContext {
    /// A junction that does nothing until `high` is `rating` volts above `low`, then avalanches.
    mutating func avalanche(from high: String, to low: String, rating: Double, key: String) {
        let target = voltage(high, low)
        let previous = state[key] ?? 0
        guard target > rating - 0.5 else {
            state[key] = target
            return
        }
        let width = 2 * SemiconductorPhysics.thermalVoltage
        let volts = rating + SemiconductorPhysics.limit(target - rating, previous: previous - rating, scale: width, critical: 0.1)
        if abs(volts - target) > 1e-9 {
            requireIteration()
        }
        state[key] = volts
        let part = Junction(forward: 0.7, breakdown: rating).breakdownBranch(volts, at: rating)
        conductance(high, low, part.g)
        current(from: high, to: low, part.i - part.g * volts)
    }

    /// A two-terminal part whose current follows straight lines between `points`, which rise in both.
    mutating func curve(from a: String, to b: String, offset: Double = 0, _ points: [(v: Double, i: Double)], key: String) {
        let target = voltage(a, b)
        let previous = state[key] ?? 0
        // A bounded step keeps Newton from jumping back and forth across a corner.
        let volts = min(max(target, previous - 0.5), previous + 0.5)
        if abs(volts - target) > 1e-9 {
            requireIteration()
        }
        state[key] = volts
        var index = 1
        while index < points.count - 1 && volts > points[index].v {
            index += 1
        }
        let (low, high) = (points[index - 1], points[index])
        let slope = (high.i - low.i) / (high.v - low.v)
        let current = low.i + slope * (volts - low.v)
        conductance(a, b, slope)
        self.current(from: a, to: b, current - slope * volts)
    }
}
