import Foundation
import CircuitCore

enum BuiltInSimulationModels {
    static let all: [ComponentSimulationModel] = [
        GroundModel(),
        VoltageSourceModel(), FunctionGeneratorModel(),
        ResistorModel(), PotentiometerModel(), CapacitorModel(), InductorModel(), FuseModel(),
        DiodeModel(modelID: "diode"), DiodeModel(modelID: "zener_diode"), DiodeModel(modelID: "led"),
        RGBLEDModel(), SevenSegmentModel(),
        SwitchModel(), SPDTSwitchModel(), DIPSwitchModel(),
        BJTModel(isPNP: false), BJTModel(isPNP: true), MOSFETModel(), OpAmpModel(), Timer555Model(),
        RaspberryPiModel(modelID: "raspberry_pi"), RaspberryPiModel(modelID: "raspberry_pi_pico"),
        LoadModel(modelID: "buzzer"), LoadModel(modelID: "dc_motor"),
        MeterModel(modelID: "voltmeter", ohms: 10e6), MeterModel(modelID: "ammeter", ohms: 0.001),
        OscilloscopeProbeModel()
    ]
}

private let openResistance = 100e6
private let closedResistance = 0.01

private func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }

/// Readings for a two-terminal part, measured from `a` to `b`.
private func twoTerminal(_ c: StampContext, _ a: String, _ b: String) -> ComponentTelemetry {
    let v = c.voltage(a, b)
    let i = c.pinCurrent(a)
    return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: abs(i) > 1e-6)
}

// MARK: - Junction helper

/// Smooth diode: exponential knee blending into a linear on-resistance, so that `i(Vf) ≈ 20 mA`.
struct Junction {
    var forward: Double
    var onResistance = 5.0
    var breakdown: Double?
    /// Voltage scale of the exponential knee: smaller turns on more sharply.
    var width = 0.03

    private static let leakage = 1e-9

    private var knee: Double { forward - 0.02 * onResistance }

    private func branch(_ excess: Double) -> (i: Double, g: Double) {
        let x = excess / width
        let softplus = x > 40 ? x : log1p(exp(x))
        let logistic = 1 / (1 + exp(-x))
        return (width * softplus / onResistance, logistic / onResistance)
    }

    func evaluate(_ v: Double) -> (i: Double, g: Double) {
        var result = branch(v - knee)
        result.i += Self.leakage * v
        result.g += Self.leakage
        if let breakdown {
            let reverse = branch(-v - (breakdown - 0.02 * onResistance))
            result.i -= reverse.i
            result.g += reverse.g
        }
        return result
    }

    /// Stamps the linearised junction between anode and cathode, returning the linearisation point.
    @discardableResult
    func stamp(_ c: inout StampContext, _ anode: String, _ cathode: String, key: String) -> (v: Double, i: Double, g: Double) {
        let target = c.voltage(anode, cathode)
        let previous = c.state[key] ?? 0
        var v = target
        // Damp steps that jump from the flat region far past a knee.
        if v > knee + 0.1 && previous < knee { v = knee + 0.1 }
        if let breakdown, v < -breakdown - 0.1, previous > -breakdown { v = -breakdown - 0.1 }
        if abs(v - target) > 1e-6 || abs(v - previous) > 1e-4 { c.requireIteration() }
        c.state[key] = v
        let e = evaluate(v)
        c.conductance(anode, cathode, e.g)
        c.current(from: anode, to: cathode, e.i - e.g * v)
        return (v, e.i, e.g)
    }
}

// MARK: - Sources

struct GroundModel: ComponentSimulationModel {
    let modelID = "ground"
    func stamp(_ context: inout StampContext) {}
    func telemetry(_ context: inout StampContext) -> ComponentTelemetry { ComponentTelemetry() }
}

private func sourceTelemetry(_ c: StampContext) -> ComponentTelemetry {
    let v = c.voltage("pos", "neg")
    let i = -c.pinCurrent("pos")
    return ComponentTelemetry(voltageDrop: v, current: i, power: v * i, isOvercurrent: abs(i) > 2, isActive: abs(i) > 1e-6)
}

struct VoltageSourceModel: ComponentSimulationModel {
    let modelID = "voltage_source"
    var isPowerSource: Bool { true }
    func referencePinID(_ descriptor: ComponentDescriptor) -> String? { "neg" }

    private func volts(_ c: StampContext) -> Double {
        guard c.component.typeID == "battery_pack_aa" else { return c.double("voltage", 5) }
        let cells = c.double("cellCount", 4)
        // An explicitly edited total voltage wins while the cell count is untouched.
        if cells == 4, let v = c.component.properties["voltage"]?.doubleValue, v != 6 { return v }
        return cells * 1.5
    }

    func stamp(_ c: inout StampContext) {
        c.source("pos", "neg", volts: volts(c), ohms: c.double("internalResistance", 0.01))
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry { sourceTelemetry(c) }
}

struct FunctionGeneratorModel: ComponentSimulationModel {
    let modelID = "function_generator"
    var isPowerSource: Bool { true }
    func referencePinID(_ descriptor: ComponentDescriptor) -> String? { "neg" }

    func stamp(_ c: inout StampContext) {
        let amplitude = c.double("amplitude", 5)
        let cycles = c.time * c.double("frequency", 2)
        let phase = cycles - floor(cycles)
        let shape: Double
        switch c.string("waveform", "Sine") {
        case "Square": shape = phase < 0.5 ? 1 : -1
        case "Triangle": shape = phase < 0.25 ? 4 * phase : (phase < 0.75 ? 2 - 4 * phase : 4 * phase - 4)
        default: shape = sin(2 * .pi * phase)
        }
        c.source("pos", "neg", volts: c.double("dcOffset", 0) + amplitude * shape, ohms: 0.1)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry { sourceTelemetry(c) }
}

// MARK: - Passives

struct ResistorModel: ComponentSimulationModel {
    let modelID = "resistor"
    func stamp(_ c: inout StampContext) {
        c.resistor("a", "b", c.double("resistance", 330))
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminal(c, "a", "b")
        t.isOvercurrent = t.power > c.double("powerRating", 0.25)
        return t
    }
}

struct PotentiometerModel: ComponentSimulationModel {
    let modelID = "potentiometer"
    func stamp(_ c: inout StampContext) {
        let total = c.double("resistance", 10_000)
        let wiper = clamp01(c.double("wiper", 0.5))
        // Wiper is the fraction of the track between terminal 1 and W.
        c.resistor("a", "wiper", max(total * wiper, 0.01))
        c.resistor("wiper", "b", max(total * (1 - wiper), 0.01))
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let upper = c.voltage("a", "wiper") * c.pinCurrent("a")
        let lower = c.voltage("b", "wiper") * c.pinCurrent("b")
        var t = twoTerminal(c, "a", "b")
        t.power = abs(upper) + abs(lower)
        t.isActive = t.power > 1e-9
        return t
    }
}

struct CapacitorModel: ComponentSimulationModel {
    let modelID = "capacitor"
    private func pins(_ c: StampContext) -> (String, String) {
        c.component.typeID == "capacitor_electrolytic" ? ("pos", "neg") : ("a", "b")
    }
    func stamp(_ c: inout StampContext) {
        guard !c.isDC else { return }
        let (a, b) = pins(c)
        let g = c.double("capacitance", 1e-4) / c.dt
        c.conductance(a, b, g)
        c.current(from: b, to: a, g * (c.state["v"] ?? 0))
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let (a, b) = pins(c)
        let t = twoTerminal(c, a, b)
        c.state["v"] = t.voltageDrop
        return t
    }
}

struct InductorModel: ComponentSimulationModel {
    let modelID = "inductor"
    func stamp(_ c: inout StampContext) {
        let r = max(c.double("seriesResistance", 1), 1e-3)
        let reactance = c.isDC ? 0 : c.double("inductance", 0.01) / c.dt
        let g = 1 / (r + reactance)
        c.conductance("a", "b", g)
        c.current(from: "a", to: "b", g * reactance * (c.state["i"] ?? 0))
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let t = twoTerminal(c, "a", "b")
        c.state["i"] = t.current
        return t
    }
}

struct FuseModel: ComponentSimulationModel {
    let modelID = "fuse"
    private func isBlown(_ c: StampContext) -> Bool {
        c.bool("blown", false) || c.state["tripped"] == 1
    }
    func stamp(_ c: inout StampContext) {
        // Editing the "blown" property (replacing the fuse) clears a tripped state.
        let flag: Double = c.bool("blown", false) ? 1 : 0
        if let last = c.state["flag"], last != flag { c.state["tripped"] = 0 }
        c.state["flag"] = flag
        c.resistor("a", "b", isBlown(c) ? 1e9 : closedResistance)
    }
    func postSolve(_ c: inout StampContext) -> Bool {
        guard !isBlown(c), abs(c.pinCurrent("a")) > c.double("maxCurrent", 0.5) else { return false }
        c.state["tripped"] = 1
        return true
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminal(c, "a", "b")
        t.isBlown = isBlown(c)
        t.isActive = !t.isBlown && abs(t.current) > 1e-6
        return t
    }
}

// MARK: - Diodes & LEDs

struct DiodeModel: ComponentSimulationModel {
    let modelID: String

    private func junction(_ c: StampContext) -> Junction {
        Junction(
            forward: c.double("forwardVoltage", modelID == "led" ? 2.0 : 0.7),
            breakdown: modelID == "zener_diode" ? c.double("zenerVoltage", 5.1) : nil
        )
    }

    func stamp(_ c: inout StampContext) {
        junction(c).stamp(&c, "anode", "cathode", key: "vj")
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminal(c, "anode", "cathode")
        if modelID == "led" {
            t.brightness = clamp01(t.current / 0.02)
            t.isOvercurrent = t.current > c.double("maxCurrent", 0.03)
            t.isActive = t.current > 1e-4
        }
        return t
    }
}

struct RGBLEDModel: ComponentSimulationModel {
    let modelID = "rgb_led"
    private static let channels = [("r", 2.0), ("g", 3.0), ("b", 3.1)]

    func stamp(_ c: inout StampContext) {
        for (pin, vf) in Self.channels {
            Junction(forward: vf).stamp(&c, pin, "cathode", key: "vj_\(pin)")
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let currents = Self.channels.map { c.pinCurrent($0.0) }
        let limit = c.double("maxCurrent", 0.03)
        var t = ComponentTelemetry()
        t.current = currents.reduce(0, +)
        t.voltageDrop = Self.channels.map { c.voltage($0.0, "cathode") }.max() ?? 0
        t.power = zip(Self.channels, currents).reduce(0) { $0 + abs(c.voltage($1.0.0, "cathode") * $1.1) }
        t.rgbBrightness = (clamp01(currents[0] / 0.02), clamp01(currents[1] / 0.02), clamp01(currents[2] / 0.02))
        t.brightness = max(t.rgbBrightness.r, t.rgbBrightness.g, t.rgbBrightness.b)
        t.isOvercurrent = currents.contains { $0 > limit }
        t.isActive = currents.contains { $0 > 1e-4 }
        return t
    }
}

struct SevenSegmentModel: ComponentSimulationModel {
    let modelID = "seven_segment"
    private static let segments = ["a", "b", "c", "d", "e", "f", "g"]

    func stamp(_ c: inout StampContext) {
        for pin in Self.segments {
            Junction(forward: 2.0).stamp(&c, pin, "com", key: "vj_\(pin)")
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry()
        for pin in Self.segments {
            let i = c.pinCurrent(pin)
            let v = c.voltage(pin, "com")
            t.segmentBrightness[pin] = clamp01(i / 0.02)
            t.current += i
            t.power += abs(v * i)
            t.voltageDrop = max(t.voltageDrop, v)
            t.isOvercurrent = t.isOvercurrent || i > 0.03
            t.isActive = t.isActive || i > 1e-4
        }
        t.brightness = t.segmentBrightness.values.max() ?? 0
        return t
    }
}

// MARK: - Switches

struct SwitchModel: ComponentSimulationModel {
    let modelID = "switch_spst"
    func stamp(_ c: inout StampContext) {
        c.resistor("a", "b", c.bool("closed", false) ? closedResistance : openResistance)
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminal(c, "a", "b")
        t.isActive = c.bool("closed", false)
        return t
    }
}

struct SPDTSwitchModel: ComponentSimulationModel {
    let modelID = "switch_spdt"
    func stamp(_ c: inout StampContext) {
        let a = c.string("position", "A") == "A"
        c.resistor("com", "a", a ? closedResistance : openResistance)
        c.resistor("com", "b", a ? openResistance : closedResistance)
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminal(c, "com", c.string("position", "A") == "A" ? "a" : "b")
        t.isActive = abs(t.current) > 1e-6
        return t
    }
}

struct DIPSwitchModel: ComponentSimulationModel {
    let modelID = "dip_switch_4"
    func stamp(_ c: inout StampContext) {
        for n in 1...4 {
            c.resistor("a\(n)", "b\(n)", c.bool("sw\(n)", n == 1) ? closedResistance : openResistance)
        }
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry()
        for n in 1...4 {
            let i = c.pinCurrent("a\(n)")
            t.current += i
            t.power += abs(i * c.voltage("a\(n)", "b\(n)"))
            t.isActive = t.isActive || c.bool("sw\(n)", n == 1)
        }
        return t
    }
}

// MARK: - Transistors & ICs

struct BJTModel: ComponentSimulationModel {
    let isPNP: Bool
    var modelID: String { isPNP ? "pnp_bjt" : "npn_bjt" }

    private static let saturationVoltage = 0.2
    private static let saturationConductance = 1.0

    /// (collector-current from, to) for the device polarity.
    private var path: (high: String, low: String) {
        isPNP ? ("emitter", "collector") : ("collector", "emitter")
    }
    private var junctionPins: (anode: String, cathode: String) {
        isPNP ? ("emitter", "base") : ("base", "emitter")
    }

    func stamp(_ c: inout StampContext) {
        let beta = c.double("beta", 100)
        let (anode, cathode) = junctionPins
        let (high, low) = path
        // Knee at 0.65 V, sharp enough that 0.4 V draws well under a nanoamp of base current.
        let be = Junction(forward: 0.7, onResistance: 2.5, width: 0.015).stamp(&c, anode, cathode, key: "vbe")
        let demand = beta * be.i
        let vce = c.voltage(high, low)
        let available = (vce - Self.saturationVoltage) * Self.saturationConductance
        let saturated = demand > 1e-7 && available < demand

        if (c.state["sat"] == 1) != saturated { c.requireIteration() }
        c.state["sat"] = saturated ? 1 : 0

        if saturated {
            let g = Self.saturationConductance
            c.conductance(high, low, g)
            c.current(from: high, to: low, -g * Self.saturationVoltage)
        } else {
            let gm = beta * be.g
            c.transconductance(from: high, to: low, control: anode, cathode, gm)
            c.current(from: high, to: low, demand - gm * be.v)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let (high, low) = path
        // Collector current: everything entering the collector.
        let ic = abs(c.pinCurrent("collector"))
        let ib = abs(c.pinCurrent("base"))
        let v = c.voltage(high, low)
        var t = ComponentTelemetry(voltageDrop: c.voltage("collector", "emitter"), current: ic)
        t.power = abs(v * ic) + abs(c.voltage("base", "emitter") * ib)
        t.isActive = ic > 1e-4
        t.isOvercurrent = ic > 0.8
        return t
    }
}

struct MOSFETModel: ComponentSimulationModel {
    let modelID = "n_mosfet"
    private static let offConductance = 1e-8

    func stamp(_ c: inout StampContext) {
        let vth = c.double("vThreshold", 2)
        let on = 1 / max(c.double("rdsOn", 0.2), 1e-3)
        let target = c.voltage("gate", "source")
        let previous = c.state["vgs"] ?? target
        let vgs = previous + min(max(target - previous, -0.5), 0.5)
        if abs(vgs - target) > 1e-6 { c.requireIteration() }
        c.state["vgs"] = vgs

        // Smoothstep from off (at Vth) to fully on (1 V above Vth).
        let x = clamp01(vgs - vth)
        let g = Self.offConductance + (on - Self.offConductance) * x * x * (3 - 2 * x)
        let slope = (on - Self.offConductance) * 6 * x * (1 - x)
        let vds = c.voltage("drain", "source")
        let gm = slope * vds
        c.conductance("drain", "source", g)
        c.transconductance(from: "drain", to: "source", control: "gate", "source", gm)
        c.current(from: "drain", to: "source", -gm * vgs)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminal(c, "drain", "source")
        t.isActive = c.voltage("gate", "source") > c.double("vThreshold", 2)
        return t
    }
}

struct OpAmpModel: ComponentSimulationModel {
    let modelID = "op_amp"
    private static let outputResistance = 75.0

    func stamp(_ c: inout StampContext) {
        let gain = c.double("openLoopGain", 10_000)
        let low = c.voltage("vee")
        let high = max(c.voltage("vcc"), low)
        let ideal = gain * c.voltage("inPos", "inNeg")
        let previous = c.state["region"] ?? 0
        var region = previous
        // Saturation is always left through the linear region to avoid rail-to-rail oscillation.
        if previous == 0 {
            if ideal > high + 1e-9 { region = 1 } else if ideal < low - 1e-9 { region = -1 }
        } else if (previous > 0 && ideal < high) || (previous < 0 && ideal > low) {
            region = 0
        }
        if region != previous { c.requireIteration() }
        c.state["region"] = region

        if region == 0 {
            c.sourceToReference("out", volts: 0, ohms: Self.outputResistance)
            // Controlled source: gain * (v+ - v-) behind the output resistance.
            c.transconductanceFromReference("out", control: "inPos", "inNeg", gain / Self.outputResistance)
        } else {
            c.sourceToReference("out", volts: region > 0 ? high : low, ohms: Self.outputResistance)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out")
        let i = -c.pinCurrent("out")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: abs(v) > 0.05)
    }
}

extension StampContext {
    /// Injects `gm * (v(cp) - v(cn))` into `pin` from the ground reference.
    mutating func transconductanceFromReference(_ pin: String, control cp: String, _ cn: String, _ gm: Double) {
        guard let node = nodes[pin], let ncp = nodes[cp], let ncn = nodes[cn] else { return }
        add(.transconductance(a: nil, b: node, cp: ncp, cn: ncn, gm: gm), nil, pin)
    }
}

struct Timer555Model: ComponentSimulationModel {
    let modelID = "timer_555"

    private func isHigh(_ c: StampContext) -> Bool {
        let inReset = c.isConnected("rst") && c.voltage("rst", "gnd") < 0.7
        return c.voltage("vcc", "gnd") > 2 && !inReset && (c.state["q"] ?? 1) == 1
    }

    func stamp(_ c: inout StampContext) {
        // Internal 5k/5k/5k divider puts CTRL at 2/3 Vcc.
        c.resistor("vcc", "ctrl", 5_000)
        c.resistor("ctrl", "gnd", 10_000)
        let high = isHigh(c)
        if high { c.resistor("vcc", "out", 10) } else { c.resistor("out", "gnd", 10) }
        c.resistor("dis", "gnd", high ? openResistance : 10)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out", "gnd")
        let i = -c.pinCurrent("out")
        let high = isHigh(c)
        let upper = c.voltage("ctrl", "gnd")
        if c.voltage("trig", "gnd") < upper / 2 {
            c.state["q"] = 1
        } else if c.voltage("thr", "gnd") > upper {
            c.state["q"] = 0
        }
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: high)
    }
}

// MARK: - Boards

struct RaspberryPiModel: ComponentSimulationModel {
    let modelID: String
    var isPowerSource: Bool { true }

    private func pins(_ d: ComponentDescriptor, _ role: PinRole, label: String? = nil) -> [String] {
        d.pins.filter { $0.role == role && (label == nil || $0.label == label) }.map(\.id)
    }
    private func rail3V3(_ d: ComponentDescriptor) -> [String] { pins(d, .powerPositive, label: "3V3") }
    private func rail5V(_ d: ComponentDescriptor) -> [String] {
        pins(d, .powerPositive).filter { !rail3V3(d).contains($0) }
    }

    func internalPinGroups(_ d: ComponentDescriptor) -> [[String]] {
        [pins(d, .ground), rail3V3(d), rail5V(d)]
    }

    func referencePinID(_ d: ComponentDescriptor) -> String? { pins(d, .ground).first }

    func stamp(_ c: inout StampContext) {
        guard let ground = pins(c.descriptor, .ground).first else { return }
        let powered = c.bool("powered", true)
        if powered {
            if let pin = rail3V3(c.descriptor).first { c.source(pin, ground, volts: 3.3, ohms: 0.1) }
            if let pin = rail5V(c.descriptor).first { c.source(pin, ground, volts: 5, ohms: 0.1) }
        }
        if powered && BoardScriptEngine.drive(&c, ground: ground, logicVoltage: 3.3) {
            return
        }
        for gpio in pins(c.descriptor, .gpio) {
            let mode = powered ? c.string("mode_\(gpio)", "LOW") : "INPUT"
            switch mode {
            case "HIGH": c.source(gpio, ground, volts: 3.3, ohms: 33)
            case "BLINK": c.source(gpio, ground, volts: c.time - floor(c.time) < 0.5 ? 3.3 : 0, ohms: 33)
            case "INPUT": c.resistor(gpio, ground, 1e6)
            default: c.source(gpio, ground, volts: 0, ohms: 33)
            }
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry()
        guard let ground = pins(c.descriptor, .ground).first else { return t }
        t.isActive = c.bool("powered", true)
        let outputs = [rail3V3(c.descriptor).first, rail5V(c.descriptor).first].compactMap { $0 } + pins(c.descriptor, .gpio)
        for pin in outputs {
            let delivered = -c.pinCurrent(pin)
            guard delivered > 0 else { continue }
            t.current += delivered
            t.power += delivered * max(c.voltage(pin, ground), 0)
        }
        for gpio in pins(c.descriptor, .gpio) where abs(c.pinCurrent(gpio)) > 0.016 {
            t.isOvercurrent = true
        }
        t.voltageDrop = rail3V3(c.descriptor).first.map { c.voltage($0, ground) } ?? 0
        return t
    }

    func problems(_ c: StampContext) -> [String] {
        BoardScriptEngine.problems(in: BoardScriptEngine.source(c), descriptor: c.descriptor)
    }
}

// MARK: - Outputs & probes

struct LoadModel: ComponentSimulationModel {
    let modelID: String
    func stamp(_ c: inout StampContext) {
        c.resistor("pos", "neg", c.double("resistance", modelID == "buzzer" ? 150 : 12))
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = twoTerminal(c, "pos", "neg")
        if modelID == "buzzer" {
            t.isActive = abs(t.voltageDrop) >= 2.0
        } else {
            t.motorRPM = t.voltageDrop / max(c.double("ratedVoltage", 6), 0.1) * 3000
            t.isActive = abs(t.motorRPM) > 1
        }
        return t
    }
}

struct MeterModel: ComponentSimulationModel {
    let modelID: String
    let ohms: Double
    func stamp(_ c: inout StampContext) { c.resistor("pos", "neg", ohms) }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry { twoTerminal(c, "pos", "neg") }
}

struct OscilloscopeProbeModel: ComponentSimulationModel {
    let modelID = "oscilloscope_probe"
    func stamp(_ c: inout StampContext) { c.sourceToReference("probe", volts: 0, ohms: 10e6) }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        ComponentTelemetry(voltageDrop: c.voltage("probe"), current: c.pinCurrent("probe"), isActive: c.isConnected("probe"))
    }
}
