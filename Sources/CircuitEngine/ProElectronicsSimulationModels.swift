import Foundation
import CircuitCore

enum ProElectronicsSimulationModels {
    static let all: [ComponentSimulationModel] = [
        JFETModel(isPChannel: false),
        JFETModel(isPChannel: true),
        VaractorModel(),
        ThyristorModel(isBidirectional: true),
        ThyristorModel(isBidirectional: false),
        DarlingtonModel(),
        SuppressorModel(),
        InstrumentationAmplifierModel(),
        SwitchingConverterModel(modelID: "buck_lm2596", isBoost: false, currentLimit: 3),
        SwitchingConverterModel(modelID: "boost_mt3608", isBoost: true, currentLimit: 2),
        CurrentSourceModel(),
        PolyfuseModel(),
        DualJKFlipFlopModel(),
        AnalogMultiplexerModel(modelID: "ic_cd4051", onResistance: 125),
        DigitalToAnalogModel()
    ]
}

private let openResistance = 100e6

/// Moves to a new operating region, asking for another solve when it changes.
private func enter(_ region: Double, _ c: inout StampContext, from previous: Double) {
    if region != previous {
        c.requireIteration()
    }
    c.state["region"] = region
}

// MARK: - JFET

/// Shichman-Hodges JFET with its two gate junctions. `|Vp|` and `Idss` set the square law.
struct JFETModel: ComponentSimulationModel {
    let isPChannel: Bool
    var modelID: String { isPChannel ? "p_jfet" : "n_jfet" }

    func stamp(_ c: inout StampContext) {
        let sign = isPChannel ? -1.0 : 1.0
        let pinchOff = max(abs(c.double("pinchOff", 3)), 0.05)
        // Idss = β·Vp², and the MOSFET square law uses kp = 2β.
        let kp = 2 * max(c.double("idss", 0.003), 1e-9) / (pinchOff * pinchOff)
        let lambda = max(c.double("lambda", 0.01), 0)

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

        let part = MOSFETModel.channel(vgs: vgs, vds: vds, threshold: -pinchOff, kp: kp, lambda: lambda)
        c.conductance(drain, source, part.gds + 1e-9)
        c.transconductance(from: drain, to: source, control: "gate", source, part.gm)
        c.current(from: drain, to: source, sign * (part.i - part.gm * vgs - part.gds * vds))

        let junction = Junction(forward: 0.7, saturation: 1e-14)
        for (end, key) in [("source", "vgsj"), ("drain", "vgdj")] {
            junction.stamp(&c, isPChannel ? end : "gate", isPChannel ? "gate" : end, key: key)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("drain", "source")
        let i = c.pinCurrent("drain")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: abs(i) > 1e-6)
    }
}

// MARK: - Varactor

/// A diode whose junction capacitance is `C0 / (1 + Vr / Vj)^m`.
struct VaractorModel: ComponentSimulationModel {
    let modelID = "varactor"

    static func capacitance(_ c: StampContext, anodeToCathode v: Double) -> Double {
        let zero = max(c.double("capacitance", 500e-12), 0)
        let potential = max(c.double("junctionPotential", 0.7), 0.1)
        // Forward bias is held at half the junction potential, where the formula is still finite.
        let ratio = max(1 - v / potential, 0.5)
        return zero / pow(ratio, c.double("grading", 0.5))
    }

    func integratedStates(_ context: StampContext) -> [String] { ["v"] }

    func stamp(_ c: inout StampContext) {
        Junction(forward: 0.7).stamp(&c, "anode", "cathode", key: "vj")
        guard !c.isDC else {
            return
        }
        // The capacitance is taken at the last accepted voltage.
        let previous = c.state["v"] ?? 0
        let g = (c.isTrapezoidal ? 2 : 1) * Self.capacitance(c, anodeToCathode: previous) / c.dt
        let history = g * previous + (c.isTrapezoidal ? c.state["i"] ?? 0 : 0)
        c.conductance("anode", "cathode", g)
        c.current(from: "cathode", to: "anode", history)
        c.state["g"] = g
        c.state["history"] = history
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("anode", "cathode")
        let i = c.pinCurrent("anode")
        if !c.isDC {
            c.state["i"] = (c.state["g"] ?? 0) * v - (c.state["history"] ?? 0)
        }
        c.state["v"] = v
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: abs(i) > 1e-6)
    }
}

// MARK: - SCR and TRIAC

/// A latching switch: off until the gate current reaches its trigger level, then on until the main
/// current falls below the holding current. A TRIAC latches in either direction.
struct ThyristorModel: ComponentSimulationModel {
    let isBidirectional: Bool
    var modelID: String { isBidirectional ? "triac" : "scr" }
    var localisesEvents: Bool { true }

    private static let onDrop = 1.0
    private static let onResistance = 0.1
    private static let gateResistance = 50.0

    private var high: String { isBidirectional ? "mt2" : "anode" }
    private var low: String { isBidirectional ? "mt1" : "cathode" }

    func stamp(_ c: inout StampContext) {
        // The state "q" is 0 when off, otherwise the sign of the conducting direction.
        let direction = c.state["q"] ?? 0
        if isBidirectional {
            c.resistor("gate", low, Self.gateResistance)
        } else {
            Junction(forward: 0.8, onResistance: Self.gateResistance).stamp(&c, "gate", low, key: "vg")
        }
        if direction == 0 {
            c.resistor(high, low, openResistance)
        } else {
            c.source(high, low, volts: direction * Self.onDrop, ohms: Self.onResistance)
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        let direction = c.state["q"] ?? 0
        let current = c.pinCurrent(high)
        var next = direction
        if direction == 0 {
            let gate = c.pinCurrent("gate")
            let trigger = c.double("gateTrigger", 0.01)
            let fires = isBidirectional ? abs(gate) >= trigger : gate >= trigger
            let voltage = c.voltage(high, low)
            if fires && voltage > Self.onDrop {
                next = 1
            } else if fires && isBidirectional && voltage < -Self.onDrop {
                next = -1
            }
        } else if current * direction < c.double("holdingCurrent", 0.01) {
            next = 0
        }
        c.state["q"] = next
        return next != direction
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage(high, low)
        let i = c.pinCurrent(high)
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isOvercurrent: abs(i) > 4, isActive: (c.state["q"] ?? 0) != 0)
    }
}

// MARK: - Darlington

/// Ebers-Moll with a base-emitter junction two diodes tall and a single base-collector junction.
struct DarlingtonModel: ComponentSimulationModel {
    let modelID = "darlington_npn"
    private static let emitterSaturation = 8.8e-13
    private static let collectorSaturation = 1e-12
    private static let reverseBeta = 2.0

    func stamp(_ c: inout StampContext) {
        let beta = max(c.double("beta", 1000), 1)

        func junction(_ other: String, key: String, scale: Double, saturation: Double) -> (v: Double, i: Double, g: Double) {
            let target = c.voltage("base", other)
            let critical = SemiconductorPhysics.criticalVoltage(scale: scale, saturation: saturation)
            let v = SemiconductorPhysics.limit(target, previous: c.state[key] ?? 0, scale: scale, critical: critical)
            if abs(v - target) > 1e-9 {
                c.requireIteration()
            }
            c.state[key] = v
            let e = SemiconductorPhysics.exponential(v / scale)
            return (v, saturation * (e.value - 1), saturation * e.slope / scale + 1e-12)
        }

        let vt = SemiconductorPhysics.thermalVoltage
        let be = junction("emitter", key: "vbe", scale: 2 * vt, saturation: Self.emitterSaturation)
        let bc = junction("collector", key: "vbc", scale: vt, saturation: Self.collectorSaturation)

        let rated = DatasheetLimits.Bipolar.tip120
        c.avalanche(from: "collector", to: "emitter", rating: c.double("vceo", rated.collectorEmitter), key: "vceo")
        c.avalanche(from: "emitter", to: "base", rating: c.double("vebo", rated.emitterBase), key: "vebo")
        c.avalanche(from: "collector", to: "base", rating: c.double("vcbo", rated.collectorBase), key: "vcbo")

        for (other, part, gain) in [("emitter", be, beta), ("collector", bc, Self.reverseBeta)] {
            let g = part.g / gain
            c.conductance("base", other, g)
            c.current(from: "base", to: other, part.i / gain - g * part.v)
        }
        c.transconductance(from: "collector", to: "emitter", control: "base", "emitter", be.g)
        c.transconductance(from: "collector", to: "emitter", control: "base", "collector", -bc.g)
        c.current(from: "collector", to: "emitter", (be.i - bc.i) - be.g * be.v + bc.g * bc.v)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let ic = abs(c.pinCurrent("collector"))
        let ib = abs(c.pinCurrent("base"))
        let vce = c.voltage("collector", "emitter")
        var t = ComponentTelemetry(voltageDrop: vce, current: ic)
        t.power = abs(vce * ic) + abs(c.voltage("base", "emitter") * ib)
        t.isActive = ic > 1e-4
        t.isOvercurrent = ic > 5
        return t
    }
}

// MARK: - TVS

/// Piecewise-linear clamp: a diode forward, and a stiff source past the breakdown voltage.
struct SuppressorModel: ComponentSimulationModel {
    var modelID = "tvs"

    func stamp(_ c: inout StampContext) {
        let reverse = c.voltage("cathode", "anode")
        let breakdown = max(c.double("breakdownVoltage", 6.8), 0.5)
        let ohms = max(c.double("dynamicResistance", 0.5), 0.001)
        let isBidirectional = c.bool("bidirectional", false)
        let previous = c.state["region"] ?? 0
        var region = previous
        // 1 clamps with the cathode positive, -1 with the anode positive.
        if previous == 0 {
            if reverse > breakdown {
                region = 1
            } else if isBidirectional && reverse < -breakdown {
                region = -1
            }
        } else if previous * reverse < breakdown {
            region = 0
        }
        enter(region, &c, from: previous)

        if !isBidirectional {
            Junction(forward: 0.8).stamp(&c, "anode", "cathode", key: "vj")
        }
        if region == 0 {
            c.resistor("anode", "cathode", openResistance)
        } else {
            c.source("cathode", "anode", volts: region * breakdown, ohms: ohms)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("anode", "cathode")
        let i = c.pinCurrent("anode")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isOvercurrent: abs(v * i) > 5, isActive: abs(i) > 1e-4)
    }
}

// MARK: - Instrumentation amplifier

/// The three op-amp topology: the inputs are copied onto the RG pins, so the current the external
/// resistor draws sets the gain `1 + 50 kΩ / RG`.
struct InstrumentationAmplifierModel: ComponentSimulationModel {
    let modelID = "ic_ina128"
    private static let feedback = 50_000.0
    private static let bufferResistance = 1.0
    private static let outputResistance = 50.0
    /// How close to each rail the output can swing.
    private static let headroom = 1.0

    func stamp(_ c: inout StampContext) {
        guard c.voltage("vcc", "vee") >= 4 else {
            return
        }
        c.outputStage("rg1", rail: nil, terms: [("inPos", nil, 1)], ohms: Self.bufferResistance)
        c.outputStage("rg2", rail: nil, terms: [("inNeg", nil, 1)], ohms: Self.bufferResistance)

        let scale = Self.feedback / Self.bufferResistance
        let ideal = c.voltage("ref") + c.voltage("inPos", "inNeg") + scale * c.voltage("inPos", "rg1")
        let top = c.voltage("vcc") - Self.headroom
        let bottom = c.voltage("vee") + Self.headroom
        let previous = c.state["region"] ?? 0
        var region = previous
        if previous == 0 {
            if ideal > top + 1e-6 {
                region = 1
            } else if ideal < bottom - 1e-6 {
                region = -1
            }
        } else if (previous > 0 && ideal < top) || (previous < 0 && ideal > bottom) {
            region = 0
        }
        enter(region, &c, from: previous)

        if region == 0 {
            c.outputStage(
                "out",
                rail: "vcc",
                terms: [("ref", nil, 1), ("inPos", "inNeg", 1), ("inPos", "rg1", scale)],
                ohms: Self.outputResistance
            )
        } else {
            let rail = region > 0 ? "vcc" : "vee"
            let offset = region > 0 ? -Self.headroom : Self.headroom
            c.outputStage("out", rail: "vcc", volts: offset, terms: [(rail, nil, 1)], ohms: Self.outputResistance)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out")
        let i = -c.pinCurrent("out")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: c.voltage("vcc", "vee") >= 4)
    }
}

// MARK: - Switching converters

/// An averaged (ripple-free) converter module: OUT holds its set point and IN draws the matching
/// power divided by the efficiency. It never sinks current, and EN left open means enabled.
struct SwitchingConverterModel: ComponentSimulationModel {
    let modelID: String
    let isBoost: Bool
    let currentLimit: Double
    private static let outputResistance = 0.05
    private static let dropout = 1.2
    private static let diodeDrop = 0.4

    private func target(_ c: StampContext) -> Double {
        let input = c.voltage("in", "gnd")
        let isDisabled = c.isConnected("en") && c.voltage("en", "gnd") < 1.2
        let set = c.double("outputVoltage", 5)
        if isBoost {
            // Disabled or set below the input, the input still passes through the diode.
            let passed = max(input - Self.diodeDrop, 0)
            return isDisabled || input < 2 ? passed : max(set, passed)
        }
        return isDisabled || input < 3 ? 0 : min(set, max(input - Self.dropout, 0))
    }

    func stamp(_ c: inout StampContext) {
        c.resistor("in", "gnd", 100_000)
        let wanted = target(c)
        let previous = c.state["target"] ?? 0
        let measured = c.voltage("out", "gnd")
        let wasSourcing = c.state["sourcing"] == 1
        let wasBlocked = c.state["blocked"] == 1
        let isBlocked = wasBlocked ? measured > wanted : wasSourcing && measured > previous + 1e-4
        // A supply too weak for the load collapses under the draw, which lets it recover, which
        // starts the converter again. The real part hiccups; here it stays off for 10 ms.
        let input = c.voltage("in", "gnd")
        if wasSourcing, (c.state["draw"] ?? 0) > 0, input < (isBoost ? 2 : 3) {
            c.state["brownout"] = c.time + 0.01
        }
        let isBrownedOut = c.time < (c.state["brownout"] ?? -1) || (c.isDC && c.state["brownout"] != nil)
        let isSourcing = !isBlocked && !isBrownedOut && wanted > 0

        let load = wasSourcing && isSourcing ? max(previous - measured, 0) / Self.outputResistance : 0
        let efficiency = min(max(c.double("efficiency", 0.85), 0.05), 1)
        // Input current from power balance, never drawing against a collapsed supply.
        let draw = load * previous / (efficiency * max(c.voltage("in", "gnd"), 1))
        let lastDraw = c.state["draw"] ?? 0

        if isBlocked != wasBlocked || isSourcing != wasSourcing
            || abs(wanted - previous) > 1e-6 || abs(draw - lastDraw) > 1e-6 {
            c.requireIteration()
        }
        c.state["blocked"] = isBlocked ? 1 : 0
        c.state["sourcing"] = isSourcing ? 1 : 0
        c.state["target"] = wanted
        c.state["load"] = load
        c.state["draw"] = draw

        guard isSourcing else {
            c.resistor("out", "gnd", openResistance)
            return
        }
        c.source("out", "gnd", volts: wanted, ohms: Self.outputResistance)
        c.current(from: "in", to: "gnd", draw)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out", "gnd")
        let load = c.state["load"] ?? 0
        let lost = c.voltage("in", "gnd") * (c.state["draw"] ?? 0) - v * load
        return ComponentTelemetry(voltageDrop: v, current: load, power: max(lost, 0), isOvercurrent: load > currentLimit, isActive: v > 0.5)
    }
}

// MARK: - Current source

/// Pushes its current out of `pos`; past the compliance voltage it becomes a voltage source.
struct CurrentSourceModel: ComponentSimulationModel {
    let modelID = "current_source"
    var isPowerSource: Bool { true }

    func referencePinID(_ descriptor: ComponentDescriptor) -> String? { "neg" }

    func stamp(_ c: inout StampContext) {
        let amps = c.double("current", 0.01) * c.sourceScale
        let compliance = max(c.double("compliance", 30), 0.1)
        let previous = c.state["region"] ?? 0
        var region = previous
        if previous == 0 && c.voltage("pos", "neg") > compliance + 1e-6 {
            region = 1
        } else if previous == 1 && compliance - c.voltage("pos", "neg") > amps {
            // Behind 1 Ω the clamp would now deliver more than the set current.
            region = 0
        }
        enter(region, &c, from: previous)

        if region == 0 {
            c.current(from: "neg", to: "pos", amps)
        } else {
            c.source("pos", "neg", volts: compliance, ohms: 1)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("pos", "neg")
        let i = -c.pinCurrent("pos")
        return ComponentTelemetry(voltageDrop: v, current: i, power: v * i, isActive: abs(i) > 1e-9)
    }
}

// MARK: - PTC fuse

/// A thermal fuse. Heat settles at (I / trip current)², trips at 1 and clears after the voltage
/// across the tripped part is removed. The DC operating point trips at once.
struct PolyfuseModel: ComponentSimulationModel {
    var modelID = "polyfuse"
    private static let trippedResistance = 1_000.0

    func stamp(_ c: inout StampContext) {
        let cold = max(c.double("resistance", 0.2), 0.001)
        c.resistor("a", "b", c.state["q"] == 1 ? Self.trippedResistance : cold)
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard c.isDC, c.state["q"] != 1, abs(c.pinCurrent("a")) > c.double("tripCurrent", 1) else {
            return false
        }
        c.state["q"] = 1
        return true
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("a", "b")
        let i = c.pinCurrent("a")
        var tripped = c.state["q"] == 1
        if !c.isDC {
            let trip = max(c.double("tripCurrent", 1), 1e-3)
            let tau = max(c.double("thermalTime", 0.5), 1e-4)
            // A tripped part is held hot by any voltage across it.
            let settled = tripped ? (abs(v) > 0.5 ? 1 : 0) : (i / trip) * (i / trip)
            let heat = settled + ((c.state["heat"] ?? 0) - settled) * exp(-c.dt / tau)
            c.state["heat"] = heat
            if !tripped && heat >= 1 {
                tripped = true
                c.state["heat"] = 1
            } else if tripped && heat < 0.25 {
                tripped = false
            }
            c.state["q"] = tripped ? 1 : 0
        }
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isOvercurrent: tripped, isActive: abs(i) > 1e-6)
    }
}

// MARK: - Logic and mixed signal

private func isPowered(_ c: StampContext) -> Bool {
    c.voltage("vcc", "gnd") >= 2
}

private func isHigh(_ c: StampContext, _ pin: String) -> Bool {
    c.voltage(pin, "gnd") > c.voltage("vcc", "gnd") / 2
}

/// 74HC73: two JK flip-flops clocked on the falling edge. An open clear pin is inactive.
struct DualJKFlipFlopModel: ComponentSimulationModel {
    let modelID = "ic_74hc73"
    var propagationDelay: Double? { 15e-9 }

    private func isCleared(_ c: StampContext, _ n: Int) -> Bool {
        c.isConnected("\(n)clr") && !isHigh(c, "\(n)clr")
    }

    func stamp(_ c: inout StampContext) {
        guard isPowered(c) else {
            return
        }
        for n in 1...2 {
            let q = !isCleared(c, n) && c.state["q\(n)"] == 1
            c.resistor("\(n)q", q ? "vcc" : "gnd", 50)
            c.resistor("\(n)nq", q ? "gnd" : "vcc", 50)
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard isPowered(c) else {
            return false
        }
        var changed = false
        for n in 1...2 {
            let level: Double = isHigh(c, "\(n)clk") ? 1 : 0
            let fell = !c.isInitialising && (c.state["clk\(n)"] ?? level) == 1 && level == 0
            c.state["clk\(n)"] = level
            var q = c.state["q\(n)"] == 1
            if isCleared(c, n) {
                q = false
            } else if fell {
                switch (isHigh(c, "\(n)j"), isHigh(c, "\(n)k")) {
                case (true, true): q.toggle()
                case (true, false): q = true
                case (false, true): q = false
                case (false, false): break
                }
            }
            if q != (c.state["q\(n)"] == 1) {
                c.state["q\(n)"] = q ? 1 : 0
                changed = true
            }
        }
        return changed
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        ComponentTelemetry(voltageDrop: c.voltage("vcc", "gnd"), current: max(-c.pinCurrent("1q"), 0), isActive: isPowered(c))
    }
}

/// An R-2R ladder DAC: OUT is `VREF × code / 256` behind 100 Ω.
struct DigitalToAnalogModel: ComponentSimulationModel {
    let modelID = "ic_dac8"

    func stamp(_ c: inout StampContext) {
        c.resistor("vref", "gnd", 10_000)
        guard isPowered(c) else {
            return
        }
        // Each bit is a logic input that switches its share of VREF onto the output.
        let terms = (0..<8).filter { isHigh(c, "d\($0)") }.map { bit in
            (plus: "vref", minus: String?.some("gnd"), gain: Double(1 << bit) / 256)
        }
        let code = (0..<8).reduce(0) { $0 | (isHigh(c, "d\($1)") ? 1 << $1 : 0) }
        if Double(code) != c.state["code"] {
            c.requireIteration()
            c.state["code"] = Double(code)
        }
        c.outputStage("out", rail: "vcc", terms: [(plus: "gnd", minus: String?.none, gain: 1)] + terms, ohms: 100)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out", "gnd")
        let i = -c.pinCurrent("out")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: isPowered(c))
    }
}
