import Foundation

/// Semiconductor equations shared by the simulation models.
enum SemiconductorPhysics {
    /// kT/q at 27 °C.
    static let thermalVoltage = 0.025852

    /// The voltage above which the exponential is so steep that Newton must be limited.
    static func criticalVoltage(scale: Double, saturation: Double) -> Double {
        scale * log(scale / (2.0.squareRoot() * saturation))
    }

    /// SPICE's `pnjlim`: keeps a Newton step from running up an exponential junction curve.
    static func limit(_ new: Double, previous old: Double, scale: Double, critical: Double) -> Double {
        guard new > critical, abs(new - old) > 2 * scale else {
            return new
        }
        if old > 0 {
            let argument = 1 + (new - old) / scale
            return argument > 0 ? old + scale * log(argument) : critical
        }
        return scale * log(new / scale)
    }

    /// `exp` that carries on as a straight line past the point where it would overflow.
    static func exponential(_ x: Double) -> (value: Double, slope: Double) {
        let limit = 80.0
        if x <= limit {
            let e = exp(x)
            return (e, e)
        }
        let e = exp(limit)
        return (e * (1 + x - limit), e)
    }
}

// MARK: - Diode

/// A Shockley diode with series resistance and, for Zeners, reverse breakdown.
///
/// `forward` is the voltage at the 20 mA reference current; the emission coefficient follows from it
/// unless one is given.
struct Junction {
    static let referenceCurrent = 0.02
    /// Current through a Zener at exactly its breakdown voltage.
    private static let breakdownCurrent = 0.005

    var forward: Double
    var onResistance: Double
    var breakdown: Double?
    var saturation: Double
    var emission: Double

    init(
        forward: Double,
        onResistance: Double = 1,
        breakdown: Double? = nil,
        saturation: Double? = nil,
        emission: Double? = nil
    ) {
        self.forward = forward
        self.onResistance = max(onResistance, 0)
        self.breakdown = breakdown
        // Wider band-gap parts (LEDs) have far smaller saturation currents.
        let chosen = max(saturation ?? (forward < 1.0 ? 1e-14 : 1e-18), 1e-30)
        self.saturation = chosen
        let drop = max(forward - Self.referenceCurrent * max(onResistance, 0), 0.1)
        let fitted = drop / (SemiconductorPhysics.thermalVoltage * log(Self.referenceCurrent / chosen + 1))
        if let emission, emission > 0 {
            self.emission = emission
        } else {
            self.emission = max(fitted, 0.05)
        }
    }

    private var scale: Double { emission * SemiconductorPhysics.thermalVoltage }

    /// Current and conductance of the exponential junction plus its series resistance.
    private func branch(_ v: Double, saturation: Double, scale: Double) -> (i: Double, g: Double) {
        guard v > 0, onResistance > 0 else {
            let e = SemiconductorPhysics.exponential(v / scale)
            return (saturation * (e.value - 1), saturation * e.slope / scale)
        }
        // Solve vd + Rs * i(vd) = v. The function is convex, so Newton from above descends onto the root.
        var vd = min(v, scale * log(v / (onResistance * saturation) + 1))
        for _ in 0..<60 {
            let e = SemiconductorPhysics.exponential(vd / scale)
            let error = vd + onResistance * saturation * (e.value - 1) - v
            let step = error / (1 + onResistance * saturation * e.slope / scale)
            vd -= step
            if abs(step) < 1e-12 {
                break
            }
        }
        let e = SemiconductorPhysics.exponential(vd / scale)
        let g = saturation * e.slope / scale
        return (saturation * (e.value - 1), g / (1 + onResistance * g))
    }

    /// The breakdown current flowing with `reverse` volts across the part, whose own breakdown is `voltage`.
    ///
    /// The series resistance carries it too, as it does in SPICE.
    func breakdownBranch(_ reverse: Double, at voltage: Double) -> (i: Double, g: Double) {
        let scale = 2 * SemiconductorPhysics.thermalVoltage
        var vd = reverse
        if onResistance > 0, reverse > voltage {
            // Solve vd + Rs * i(vd) = reverse. The function is convex, so Newton from above descends onto the root.
            vd = min(reverse, voltage + scale * log((reverse - voltage) / (onResistance * Self.breakdownCurrent) + 1))
        }
        if onResistance > 0 {
            for _ in 0..<60 {
                let e = SemiconductorPhysics.exponential((vd - voltage) / scale)
                let error = vd + onResistance * Self.breakdownCurrent * e.value - reverse
                let step = error / (1 + onResistance * Self.breakdownCurrent * e.slope / scale)
                vd -= step
                if abs(step) < 1e-12 {
                    break
                }
            }
        }
        let e = SemiconductorPhysics.exponential((vd - voltage) / scale)
        let g = Self.breakdownCurrent * e.slope / scale
        return (Self.breakdownCurrent * e.value, g / (1 + onResistance * g))
    }

    func evaluate(_ v: Double) -> (i: Double, g: Double) {
        var result = branch(v, saturation: saturation, scale: scale)
        if let breakdown {
            let reverse = breakdownBranch(-v, at: breakdown)
            result.i -= reverse.i
            result.g += reverse.g
        }
        // A little leakage keeps nodes behind reverse-biased junctions well conditioned.
        result.i += 1e-9 * v
        result.g += 1e-9
        return result
    }

    /// Stamps the linearised junction between anode and cathode, returning the linearisation point.
    @discardableResult
    func stamp(_ c: inout StampContext, _ anode: String, _ cathode: String, key: String) -> (v: Double, i: Double, g: Double) {
        let target = c.voltage(anode, cathode)
        let previous = c.state[key] ?? 0
        let critical = SemiconductorPhysics.criticalVoltage(scale: scale, saturation: saturation)
        var v = SemiconductorPhysics.limit(target, previous: previous, scale: scale, critical: critical)
        if let breakdown, -target > breakdown - 0.3 {
            let width = 2 * SemiconductorPhysics.thermalVoltage
            v = -breakdown - SemiconductorPhysics.limit(
                -target - breakdown,
                previous: -previous - breakdown,
                scale: width,
                critical: 0.1
            )
        }
        if abs(v - target) > 1e-9 {
            c.requireIteration()
        }
        c.state[key] = v
        let e = evaluate(v)
        c.conductance(anode, cathode, e.g)
        c.current(from: anode, to: cathode, e.i - e.g * v)
        return (v, e.i, e.g)
    }
}

// MARK: - Bipolar transistor

/// Ebers-Moll in transport form: covers cutoff, forward active, saturation and reverse active.
struct BJTModel: ComponentSimulationModel {
    let isPNP: Bool
    var modelID: String { isPNP ? "pnp_bjt" : "npn_bjt" }

    func stamp(_ c: inout StampContext) {
        let saturation = max(c.double("saturationCurrent", 1e-14), 1e-20)
        let forwardBeta = max(c.double("beta", 100), 1e-3)
        let reverseBeta = max(c.double("betaReverse", 2), 1e-3)
        let vt = SemiconductorPhysics.thermalVoltage
        let critical = SemiconductorPhysics.criticalVoltage(scale: vt, saturation: saturation)
        // Junction voltages are taken in the device's own polarity.
        let sign = isPNP ? -1.0 : 1.0

        func junction(_ other: String, key: String) -> (v: Double, i: Double, g: Double) {
            let target = sign * c.voltage("base", other)
            let v = SemiconductorPhysics.limit(target, previous: c.state[key] ?? 0, scale: vt, critical: critical)
            if abs(v - target) > 1e-9 {
                c.requireIteration()
            }
            c.state[key] = v
            let e = SemiconductorPhysics.exponential(v / vt)
            return (v, saturation * (e.value - 1), saturation * e.slope / vt + 1e-12)
        }

        let be = junction("emitter", key: "vbe")
        let bc = junction("collector", key: "vbc")

        let rated = isPNP ? DatasheetLimits.Bipolar.pnp2N3906 : .npn2N2222
        let (collector, emitter) = isPNP ? ("emitter", "collector") : ("collector", "emitter")
        c.avalanche(from: collector, to: emitter, rating: c.double("vceo", rated.collectorEmitter), key: "vceo")
        for (other, rating, key) in [("emitter", c.double("vebo", rated.emitterBase), "vebo"), ("collector", c.double("vcbo", rated.collectorBase), "vcbo")] {
            // The reverse direction of each base junction.
            c.avalanche(from: isPNP ? "base" : other, to: isPNP ? other : "base", rating: rating, key: key)
        }

        // Base diodes carry the recombination current of each junction.
        for (other, part, beta) in [("emitter", be, forwardBeta), ("collector", bc, reverseBeta)] {
            let g = part.g / beta
            c.conductance("base", other, g)
            c.current(from: "base", to: other, sign * (part.i / beta - g * part.v))
        }

        // Transported current from collector to emitter, widened by the Early effect.
        let earlyVoltage = c.double("earlyVoltage", 0)
        let early = earlyVoltage > 0 ? max(1 - bc.v / earlyVoltage, 0.1) : 1
        let slope = earlyVoltage > 0 ? (be.i - bc.i) / earlyVoltage : 0
        let forwardSlope = be.g * early
        let reverseSlope = -bc.g * early - slope
        c.transconductance(from: "collector", to: "emitter", control: "base", "emitter", forwardSlope)
        c.transconductance(from: "collector", to: "emitter", control: "base", "collector", reverseSlope)
        c.current(from: "collector", to: "emitter", sign * ((be.i - bc.i) * early - forwardSlope * be.v - reverseSlope * bc.v))
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let ic = abs(c.pinCurrent("collector"))
        let ib = abs(c.pinCurrent("base"))
        let vce = isPNP ? c.voltage("emitter", "collector") : c.voltage("collector", "emitter")
        var t = ComponentTelemetry(voltageDrop: c.voltage("collector", "emitter"), current: ic)
        t.power = abs(vce * ic) + abs(c.voltage("base", "emitter") * ib)
        t.isActive = ic > 1e-4
        t.isOvercurrent = ic > 0.8
        return t
    }
}

// MARK: - MOSFET

/// Level-1 (square law) enhancement MOSFET with channel length modulation and its body diode.
///
/// `vThreshold` is a magnitude for both polarities. With `kp` left at 0 it is chosen so the
/// on-resistance equals `rdsOn` at a 10 V gate drive.
struct MOSFETModel: ComponentSimulationModel {
    let isPChannel: Bool
    var modelID: String { isPChannel ? "p_mosfet" : "n_mosfet" }

    static func transconductanceParameter(_ c: StampContext) -> Double {
        let given = c.double("kp", 0)
        if given > 0 {
            return given
        }
        let overdrive = max(10 - c.double("vThreshold", 2), 1)
        return 1 / (max(c.double("rdsOn", 0.2), 1e-3) * overdrive)
    }

    /// Drain current and its slopes for `vds >= 0`.
    static func channel(vgs: Double, vds: Double, threshold: Double, kp: Double, lambda: Double) -> (i: Double, gm: Double, gds: Double) {
        let overdrive = vgs - threshold
        guard overdrive > 0 else {
            return (0, 0, 0)
        }
        let modulation = 1 + lambda * vds
        if vds < overdrive {
            let core = overdrive * vds - 0.5 * vds * vds
            return (
                kp * core * modulation,
                kp * vds * modulation,
                kp * ((overdrive - vds) * modulation + core * lambda)
            )
        }
        let core = 0.5 * kp * overdrive * overdrive
        return (core * modulation, kp * overdrive * modulation, core * lambda)
    }

    func stamp(_ c: inout StampContext) {
        let sign = isPChannel ? -1.0 : 1.0
        let threshold = c.double("vThreshold", 2)
        let kp = Self.transconductanceParameter(c)
        let lambda = max(c.double("lambda", 0.01), 0)

        // The channel is symmetric: whichever end is lower (in device polarity) acts as the source.
        let isReversed = sign * c.voltage("drain", "source") < 0
        let drain = isReversed ? "source" : "drain"
        let source = isReversed ? "drain" : "source"

        let targetGate = sign * c.voltage("gate", source)
        let previous = c.state["vgs"] ?? 0
        let reach = max(0.5, 0.5 * abs(previous))
        let vgs = min(max(targetGate, previous - reach), previous + reach)
        if abs(vgs - targetGate) > 1e-9 {
            c.requireIteration()
        }
        c.state["vgs"] = vgs
        let vds = sign * c.voltage(drain, source)

        let part = Self.channel(vgs: vgs, vds: vds, threshold: threshold, kp: kp, lambda: lambda)
        c.conductance(drain, source, part.gds + 1e-9)
        c.transconductance(from: drain, to: source, control: "gate", source, part.gm)
        c.current(from: drain, to: source, sign * (part.i - part.gm * vgs - part.gds * vds))

        // Body diode from source to drain (drain to source for P-channel). Past its rating it avalanches,
        // which is where the energy of an unclamped inductive load goes.
        let typical = isPChannel ? DatasheetLimits.MOSFET.pChannelBreakdown : DatasheetLimits.MOSFET.nChannelBreakdown
        let rating = max(c.double("breakdownVoltage", typical), 1)
        let body = Junction(forward: 0.8, onResistance: 0.05, breakdown: rating, saturation: 1e-12)
        body.stamp(&c, isPChannel ? "drain" : "source", isPChannel ? "source" : "drain", key: "vbody")
    }

    func problems(_ c: StampContext) -> [String] {
        abs(c.voltage("gate", "source")) > DatasheetLimits.MOSFET.gateRating
            ? ["the gate is more than 20 V from the source, past its rating"]
            : []
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("drain", "source")
        let i = c.pinCurrent("drain")
        let drive = (isPChannel ? -1.0 : 1.0) * c.voltage("gate", "source")
        var t = ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i))
        t.isActive = drive > c.double("vThreshold", 2)
        return t
    }
}

// MARK: - Coupled inductors

/// Two windings with self inductances `L1`, `L2` and mutual inductance `k√(L1·L2)`.
struct TransformerParameters {
    var primaryInductance: Double
    var secondaryInductance: Double
    var mutualInductance: Double
    var resistance: Double

    init(_ c: StampContext) {
        let ratio = max(c.double("secondaryTurns", 100), 1e-3) / max(c.double("primaryTurns", 1000), 1e-3)
        let coupling = min(max(c.double("coupling", 0.999), 0), 0.999_999)
        primaryInductance = max(c.double("primaryInductance", 10), 1e-9)
        secondaryInductance = primaryInductance * ratio * ratio
        mutualInductance = coupling * (primaryInductance * secondaryInductance).squareRoot()
        resistance = max(c.double("windingResistance", 0.5), 1e-3)
    }
}

/// Dots are on P1 and S1. DC sees only the winding resistances, so it cannot cross.
struct TransformerModel: ComponentSimulationModel {
    let modelID = "transformer"

    func integratedStates(_ context: StampContext) -> [String] { ["i1", "i2"] }

    func stamp(_ c: inout StampContext) {
        let p = TransformerParameters(c)
        guard !c.isDC else {
            c.resistor("p1", "p2", p.resistance)
            c.resistor("s1", "s2", p.resistance)
            return
        }
        // Companion model: (R + a·L) i = v + history, with a = 1/h (Euler) or 2/h (trapezoidal).
        let a = (c.isTrapezoidal ? 2 : 1) / c.dt
        let z11 = p.resistance + a * p.primaryInductance
        let z22 = p.resistance + a * p.secondaryInductance
        let z12 = a * p.mutualInductance
        let determinant = z11 * z22 - z12 * z12
        let y11 = z22 / determinant
        let y22 = z11 / determinant
        let y12 = -z12 / determinant

        let i1 = c.state["i1"] ?? 0
        let i2 = c.state["i2"] ?? 0
        var h1 = a * (p.primaryInductance * i1 + p.mutualInductance * i2)
        var h2 = a * (p.mutualInductance * i1 + p.secondaryInductance * i2)
        if c.isTrapezoidal {
            h1 += (c.state["v1"] ?? 0) - p.resistance * i1
            h2 += (c.state["v2"] ?? 0) - p.resistance * i2
        }

        c.conductance("p1", "p2", y11)
        c.conductance("s1", "s2", y22)
        c.transconductance(from: "p1", to: "p2", control: "s1", "s2", y12)
        c.transconductance(from: "s1", to: "s2", control: "p1", "p2", y12)
        c.current(from: "p1", to: "p2", y11 * h1 + y12 * h2)
        c.current(from: "s1", to: "s2", y12 * h1 + y22 * h2)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        c.state["i1"] = c.pinCurrent("p1")
        c.state["i2"] = c.pinCurrent("s1")
        c.state["v1"] = c.voltage("p1", "p2")
        c.state["v2"] = c.voltage("s1", "s2")
        let v = c.voltage("s1", "s2")
        let i = -c.pinCurrent("s1")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: abs(v) > 0.05)
    }
}
