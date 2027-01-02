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
        BJTModel(isPNP: false), BJTModel(isPNP: true), MOSFETModel(isPChannel: false), MOSFETModel(isPChannel: true),
        OpAmpModel(), Timer555Model(),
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

    func maximumStep(_ c: StampContext) -> Double? {
        let frequency = c.double("frequency", 2)
        guard frequency > 0, c.double("amplitude", 5) != 0 else {
            return nil
        }
        return 1 / (frequency * 64)
    }

    func nextEvent(_ c: StampContext, after time: Double) -> Double? {
        let frequency = c.double("frequency", 2)
        guard frequency > 0, c.string("waveform", "Sine") == "Square" else {
            return nil
        }
        return PeriodicEdges.next(after: time, frequency: frequency, duty: 0.5)
    }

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

/// The trapezoidal rule answers a jump it cannot resolve by flipping a value's sign every step, without
/// it ever dying away. Two flips in a row is that, and a backward Euler step settles it.
private func isRinging(_ c: StampContext, _ key: String) -> Bool {
    let now = c.state[key] ?? 0
    let before = c.state["\(key)1"] ?? 0
    let earlier = c.state["\(key)2"] ?? 0
    return now * before < 0 && before * earlier < 0
}

/// Stores the newest value of `key`, keeping the two before it.
private func record(_ c: inout StampContext, _ key: String, _ value: Double) {
    c.state["\(key)2"] = c.state["\(key)1"] ?? 0
    c.state["\(key)1"] = c.state[key] ?? 0
    c.state[key] = value
}

struct CapacitorModel: ComponentSimulationModel {
    let modelID = "capacitor"
    private func pins(_ c: StampContext) -> (String, String) {
        c.component.typeID == "capacitor_electrolytic" ? ("pos", "neg") : ("a", "b")
    }
    func integratedStates(_ context: StampContext) -> [String] { ["v"] }
    func stamp(_ c: inout StampContext) {
        guard !c.isDC else { return }
        let (a, b) = pins(c)
        let trapezoidal = c.isTrapezoidal && !isRinging(c, "i")
        let g = (trapezoidal ? 2 : 1) * c.double("capacitance", 1e-4) / c.dt
        let history = g * (c.state["v"] ?? 0) + (trapezoidal ? c.state["i"] ?? 0 : 0)
        c.conductance(a, b, g)
        c.current(from: b, to: a, history)
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let (a, b) = pins(c)
        let t = twoTerminal(c, a, b)
        c.state["v"] = t.voltageDrop
        record(&c, "i", t.current)
        return t
    }
}

struct InductorModel: ComponentSimulationModel {
    let modelID = "inductor"
    func integratedStates(_ context: StampContext) -> [String] { ["i"] }
    func stamp(_ c: inout StampContext) {
        let r = max(c.double("seriesResistance", 1), 1e-3)
        guard !c.isDC else {
            c.conductance("a", "b", 1 / r)
            return
        }
        let trapezoidal = c.isTrapezoidal && !isRinging(c, "v")
        let reactance = (trapezoidal ? 2 : 1) * c.double("inductance", 0.01) / c.dt
        let g = 1 / (r + reactance)
        let previous = c.state["i"] ?? 0
        var history = reactance * previous
        if trapezoidal {
            history += (c.state["v"] ?? 0) - r * previous
        }
        c.conductance("a", "b", g)
        c.current(from: "a", to: "b", g * history)
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let t = twoTerminal(c, "a", "b")
        c.state["i"] = t.current
        record(&c, "v", t.voltageDrop)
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
        if let last = c.state["flag"], last != flag {
            c.state["tripped"] = 0
            c.state["i2t"] = 0
        }
        c.state["flag"] = flag
        c.resistor("a", "b", isBlown(c) ? 1e9 : closedResistance)
    }
    /// The melting integral in A²s: the property if set, else 20 ms at the rated current squared.
    static func meltingIntegral(_ c: StampContext) -> Double {
        let given = c.double("meltingI2t", 0)
        let rating = c.double("maxCurrent", 0.5)
        return given > 0 ? given : 0.02 * rating * rating
    }

    /// The integral of `I² - Irated²` after this substep. It drains away while under the rating.
    private func accumulated(_ c: StampContext) -> Double {
        let current = c.pinCurrent("a")
        let rating = c.double("maxCurrent", 0.5)
        let previous = c.state["i2t"] ?? 0
        guard abs(current) > rating else {
            return previous * exp(-c.dt)
        }
        return previous + (current * current - rating * rating) * c.dt
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard !isBlown(c), abs(c.pinCurrent("a")) > c.double("maxCurrent", 0.5) else { return false }
        // A DC operating point holds for ever, so any overload blows the fuse.
        guard c.isDC || accumulated(c) >= Self.meltingIntegral(c) else { return false }
        c.state["tripped"] = 1
        return true
    }
    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        if !c.isDC && !isBlown(c) {
            c.state["i2t"] = accumulated(c)
        }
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
            onResistance: c.double("seriesResistance", 1),
            breakdown: modelID == "zener_diode" ? c.double("zenerVoltage", 5.1) : nil,
            saturation: c.double("saturationCurrent", 0) > 0 ? c.double("saturationCurrent", 0) : nil,
            emission: c.double("emission", 0)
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

/// An LM741: its output stops short of the rails, by more the harder it is loaded, and gives no
/// more than its short-circuit current.
struct OpAmpModel: ComponentSimulationModel {
    let modelID = "op_amp"
    private typealias Part = DatasheetLimits.LM741

    private func hasHeadroom(_ c: StampContext) -> Bool {
        let lost = (c.isConnected("vcc") ? Part.headroom : 0) + (c.isConnected("vee") ? Part.headroom : 0)
        return c.voltage("vcc", "vee") >= lost
    }

    /// The highest and lowest the output can go. An unwired rail reads as ground, with no headroom.
    private func swing(_ c: StampContext) -> (low: Double, high: Double) {
        let low = c.voltage("vee") + (c.isConnected("vee") ? Part.headroom : 0)
        let high = c.voltage("vcc") - (c.isConnected("vcc") ? Part.headroom : 0)
        if !hasHeadroom(c) {
            let middle = (c.voltage("vcc") + c.voltage("vee")) / 2
            return (middle, middle)
        }
        return (low, high)
    }

    func stamp(_ c: inout StampContext) {
        let gain = c.double("openLoopGain", Part.openLoopGain)
        let (low, high) = swing(c)
        // Too little supply, or a reversed one, leaves the output between the rails whatever the input
        // is. The first stamp of all has no solved voltages to judge the supply by.
        let isStarved = c.state["hasStamped"] == 1 && !hasHeadroom(c)
        if isStarved != (c.state["starved"] == 1) { c.requireIteration() }
        c.state["hasStamped"] = 1
        c.state["starved"] = isStarved ? 1 : 0
        if isStarved {
            c.state["region"] = 0
            c.state["limit"] = 0
            let sourcing: Double = high >= c.voltage("out") ? 1 : 0
            if sourcing != (c.state["sourcing"] ?? 1) { c.requireIteration() }
            c.state["sourcing"] = sourcing
            c.outputStage(
                "out", rail: sourcing == 1 ? "vcc" : "vee",
                terms: [("vcc", nil, 0.5), ("vee", nil, 0.5)], ohms: Part.saturatedResistance
            )
            return
        }
        let ideal = gain * c.voltage("inPos", "inNeg")
        let previous = c.state["region"] ?? 0
        var region = previous
        let changes = c.state["regionChanges"] ?? 0
        // A clipping output has the larger resistance, so the load current lowers the point at which
        // clipping starts. Both sides of that point then give the same output.
        // The voltages were solved with the previous region, so its target at those same voltages gives
        // the current. The target worked out an iteration ago belongs to other voltages, and would put
        // the clipping point volts away on a low supply.
        let held = previous == 0 ? ideal : (previous > 0 ? high : low)
        let flowing = held - c.voltage("out")
        let amps = min(max(flowing / (previous == 0 ? Part.outputResistance : Part.saturatedResistance), -Part.shortCircuitCurrent), Part.shortCircuitCurrent)
        let extra = Part.saturatedResistance - Part.outputResistance
        let ceiling = high - extra * max(amps, 0)
        let floor = low - extra * min(amps, 0)
        // Saturation is left through the linear region to avoid rail-to-rail oscillation. With positive
        // feedback that never settles, so after a few tries the output goes straight to the rail asked for.
        if changes >= 4 {
            region = ideal > ceiling + 1e-9 ? 1 : (ideal < floor - 1e-9 ? -1 : 0)
        } else if previous == 0 {
            if ideal > ceiling + 1e-9 { region = 1 } else if ideal < floor - 1e-9 { region = -1 }
        } else if (previous > 0 && ideal < ceiling) || (previous < 0 && ideal > floor) {
            region = 0
        }
        if region != previous {
            c.requireIteration()
            c.state["regionChanges"] = changes + 1
        }
        c.state["region"] = region

        // The output current comes from V+ when sourcing and returns into V- when sinking.
        let target = region == 0 ? ideal : (region > 0 ? high : low)
        let sourcing: Double = target >= c.voltage("out") ? 1 : 0
        if sourcing != (c.state["sourcing"] ?? 1) { c.requireIteration() }
        c.state["sourcing"] = sourcing
        let rail = sourcing == 1 ? "vcc" : "vee"
        let ohms = region == 0 ? Part.outputResistance : Part.saturatedResistance

        // Current limit: +1 or -1 while the output is giving all it can in that direction.
        let wanted = (target - c.voltage("out")) / ohms
        let limited = c.state["limit"] ?? 0
        var limit = limited
        let limitChanges = c.state["limitChanges"] ?? 0
        if limited == 0 {
            // Judged only once the voltages have come from a solution with the current region.
            if region == previous && abs(wanted) > Part.shortCircuitCurrent * 1.001 && limitChanges < 8 {
                limit = wanted > 0 ? 1 : -1
            }
        } else if wanted * limited < Part.shortCircuitCurrent {
            limit = 0
        }
        if limit != limited {
            c.requireIteration()
            c.state["limitChanges"] = limitChanges + 1
        }
        c.state["limit"] = limit

        if limit != 0 {
            c.currentStage("out", rail: rail, amps: limit * Part.shortCircuitCurrent)
        } else if region == 0 {
            c.outputStage("out", rail: rail, terms: [("inPos", "inNeg", gain)], ohms: ohms)
        } else {
            let limitPin = region > 0 ? "vcc" : "vee"
            let wired = c.isConnected(limitPin)
            c.outputStage(
                "out", rail: rail, volts: wired ? -region * Part.headroom : 0,
                terms: wired ? [(limitPin, nil, 1)] : [], ohms: ohms
            )
        }
    }

    func problems(_ c: StampContext) -> [String] {
        guard c.isConnected("vcc") else {
            return []
        }
        var found: [String] = []
        let span = c.voltage("vcc", "vee")
        if span < -0.5 {
            found.append("the power supply rails are reversed (V+ is below V−)")
        } else if span > Part.ratedSupplySpan.upperBound {
            found.append("the supply is more than the ±22 V it can stand")
        } else if span > 0.5 && span < Part.ratedSupplySpan.lowerBound {
            found.append("an LM741 is specified from ±10 V, so a real one may not work on this supply")
        }
        let bottom = c.voltage("vee") + Part.inputMargin
        let top = c.voltage("vcc") - Part.inputMargin
        let inputs = ["inPos", "inNeg"].filter { c.isConnected($0) }.map { c.voltage($0) }
        if span >= Part.ratedSupplySpan.lowerBound && inputs.contains(where: { $0 < bottom || $0 > top }) {
            found.append("an input is within 2 V of a supply rail, outside its input range")
        }
        return found
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        c.state["regionChanges"] = 0
        c.state["limitChanges"] = 0
        let v = c.voltage("out")
        let i = -c.pinCurrent("out")
        return ComponentTelemetry(
            voltageDrop: v, current: i, power: abs(v * i),
            isOvercurrent: (c.state["limit"] ?? 0) != 0, isActive: abs(v) > 0.05
        )
    }
}

/// An NE555. Its output stops more than a volt short of the supply and rises off ground when loaded.
struct Timer555Model: ComponentSimulationModel {
    let modelID = "timer_555"
    var propagationDelay: Double? { 100e-9 }
    var localisesEvents: Bool { true }
    private typealias Part = DatasheetLimits.NE555

    private func isPowered(_ c: StampContext) -> Bool { c.voltage("vcc", "gnd") > 2 }

    private func isInReset(_ c: StampContext) -> Bool {
        c.isConnected("rst") && c.voltage("rst", "gnd") < 0.7
    }

    private func isHigh(_ c: StampContext) -> Bool {
        isPowered(c) && !isInReset(c) && (c.state["q"] ?? 1) == 1
    }

    func stamp(_ c: inout StampContext) {
        // Internal 5k/5k/5k divider puts CTRL at 2/3 Vcc.
        c.resistor("vcc", "ctrl", 5_000)
        c.resistor("ctrl", "gnd", 10_000)
        c.resistor("out", "gnd", 100_000)
        let high = isHigh(c)
        if high {
            c.curve(from: "vcc", to: "out", Part.highDrop, key: "vhigh")
        } else {
            c.curve(from: "out", to: "gnd", Part.low, key: "vlow")
        }
        c.resistor("dis", "gnd", high ? openResistance : 10)
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard isPowered(c) else { return false }
        let previous = c.state["q"] ?? 1
        let upper = c.voltage("ctrl", "gnd")
        var q = previous
        // TRIG wins over THR, as in the real part.
        if c.voltage("trig", "gnd") < upper / 2 {
            q = 1
        } else if c.voltage("thr", "gnd") > upper {
            q = 0
        }
        if isInReset(c) { q = 0 }
        c.state["q"] = q
        return q != previous
    }

    func problems(_ c: StampContext) -> [String] {
        let supply = c.voltage("vcc", "gnd")
        if supply < -0.5 {
            return ["the power supply is reversed (VCC is below GND)"]
        }
        guard supply > 0.5, !Part.supply.contains(supply) else {
            return []
        }
        return ["an NE555 is specified from 4.5 V to 16 V"]
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out", "gnd")
        let i = -c.pinCurrent("out")
        return ComponentTelemetry(
            voltageDrop: v, current: i, power: abs(v * i),
            isOvercurrent: abs(i) > Part.outputCurrent, isActive: isHigh(c)
        )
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

    func nextEvent(_ c: StampContext, after time: Double) -> Double? {
        BoardScriptEngine.nextEvent(c, pins: pins(c.descriptor, .gpio), after: time)
    }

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
