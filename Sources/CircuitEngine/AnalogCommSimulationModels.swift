import Foundation
import CircuitCore

enum AnalogCommSimulationModels {
    static let all: [ComponentSimulationModel] = [
        DecadeCounterModel(),
        SchmittInverterModel(),
        DualOpAmpModel(),
        QuadComparatorModel(),
        AudioAmplifierModel(),
        BridgeRectifierModel(),
        TransformerModel(),
        SolidStateRelayModel(),
        QuadSevenSegmentModel(),
        ElectretMicrophoneModel()
    ]
}

private let minimumSupply = 2.0
private let openResistance = 100e6
private let logicOutputResistance = 50.0

private func isPowered(_ c: StampContext) -> Bool {
    c.voltage("vcc", "gnd") >= minimumSupply
}

private func isHigh(_ c: StampContext, _ pin: String) -> Bool {
    c.voltage(pin, "gnd") > c.voltage("vcc", "gnd") / 2
}

private func drive(_ c: inout StampContext, _ pin: String, _ isOn: Bool) {
    guard isPowered(c) else {
        return
    }
    c.source(pin, "gnd", volts: isOn ? c.voltage("vcc", "gnd") : 0, ohms: logicOutputResistance)
}

private func outputTelemetry(_ c: StampContext, outputs: [String]) -> ComponentTelemetry {
    var t = ComponentTelemetry(voltageDrop: c.voltage("vcc", "gnd"), isActive: isPowered(c))
    for output in outputs {
        let delivered = -c.pinCurrent(output)
        if delivered > 0 {
            t.current += delivered
            t.power += delivered * max(c.voltage(output, "gnd"), 0)
        }
        t.isOvercurrent = t.isOvercurrent || abs(delivered) > 0.04
    }
    return t
}

/// Stamps an amplifier output that follows `gain * (v(positive) - v(negative)) + offset`
/// until it reaches a rail. `supplyShare` adds that fraction of the supply to the output.
private func stampAmplifier(
    _ c: inout StampContext,
    output: String,
    positive: String,
    negative: String,
    gain: Double,
    supplyShare: Double,
    headroom: Double,
    ohms: Double,
    key: String
) {
    let ground = c.voltage("gnd")
    let supply = c.voltage("vcc", "gnd")
    let low = ground
    let high = max(c.voltage("vcc") - headroom, low)
    let ideal = ground + supplyShare * supply + gain * c.voltage(positive, negative)
    let previous = c.state[key] ?? 0
    var region = previous
    // Saturation is always left through the linear region to avoid rail-to-rail oscillation.
    if previous == 0 {
        if ideal > high + 1e-9 {
            region = 1
        } else if ideal < low - 1e-9 {
            region = -1
        }
    } else if (previous > 0 && ideal < high) || (previous < 0 && ideal > low) {
        region = 0
    }
    if region != previous {
        c.requireIteration()
    }
    c.state[key] = region

    if region == 0 {
        c.conductance(output, "gnd", 1 / ohms)
        c.transconductance(from: "gnd", to: output, control: positive, negative, gain / ohms)
        if supplyShare > 0 {
            c.transconductance(from: "gnd", to: output, control: "vcc", "gnd", supplyShare / ohms)
        }
    } else {
        c.sourceToReference(output, volts: region > 0 ? high : low, ohms: ohms)
    }
}

// MARK: - Logic

/// CD4017: one of ten outputs is high. CLK counts on its rising edge while EN (clock inhibit) is low.
struct DecadeCounterModel: ComponentSimulationModel {
    let modelID = "ic_cd4017"
    private static let outputs = (0...9).map { "q\($0)" }

    private func isAsserted(_ c: StampContext, _ pin: String) -> Bool {
        c.isConnected(pin) && isHigh(c, pin)
    }

    private func count(_ c: StampContext) -> Int {
        isAsserted(c, "rst") ? 0 : Int(c.state["count"] ?? 0)
    }

    func stamp(_ c: inout StampContext) {
        let value = count(c)
        for (index, pin) in Self.outputs.enumerated() {
            drive(&c, pin, index == value)
        }
        drive(&c, "co", value < 5)
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard isPowered(c) else {
            return false
        }
        let level: Double = isHigh(c, "clk") ? 1 : 0
        let rose = (c.state["clk"] ?? level) == 0 && level == 1
        c.state["clk"] = level
        let previous = c.state["count"] ?? 0
        var value = previous
        if isAsserted(c, "rst") {
            value = 0
        } else if rose && !isAsserted(c, "en") {
            value = Double((Int(value) + 1) % 10)
        }
        c.state["count"] = value
        return value != previous
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        outputTelemetry(c, outputs: Self.outputs + ["co"])
    }
}

/// 74HC14: each output flips only when its input passes Vt+ going up or Vt− going down.
struct SchmittInverterModel: ComponentSimulationModel {
    let modelID = "ic_74hc14"

    func stamp(_ c: inout StampContext) {
        for n in 1...6 {
            drive(&c, "\(n)y", (c.state["in\(n)"] ?? 0) == 0)
        }
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        guard isPowered(c) else {
            return false
        }
        let supply = c.voltage("vcc", "gnd")
        let upper = c.double("vtPlus", 0.55) * supply
        let lower = c.double("vtMinus", 0.33) * supply
        var changed = false
        for n in 1...6 {
            let input = c.voltage("\(n)a", "gnd")
            let previous = c.state["in\(n)"] ?? 0
            var level = previous
            if input > upper {
                level = 1
            } else if input < lower {
                level = 0
            }
            c.state["in\(n)"] = level
            changed = changed || level != previous
        }
        return changed
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        outputTelemetry(c, outputs: (1...6).map { "\($0)y" })
    }
}

// MARK: - Analog

/// LM358: outputs swing from ground to 1.5 V below the supply.
struct DualOpAmpModel: ComponentSimulationModel {
    let modelID = "ic_lm358"

    func stamp(_ c: inout StampContext) {
        guard isPowered(c) else {
            return
        }
        for n in 1...2 {
            stampAmplifier(&c, output: "\(n)out", positive: "\(n)pos", negative: "\(n)neg",
                           gain: 10_000, supplyShare: 0, headroom: 1.5, ohms: 75, key: "region\(n)")
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        outputTelemetry(c, outputs: ["1out", "2out"])
    }
}

/// LM339: an output sinks to ground while IN+ is below IN−, and floats otherwise.
struct QuadComparatorModel: ComponentSimulationModel {
    let modelID = "ic_lm339"
    private static let hysteresis = 0.002

    func stamp(_ c: inout StampContext) {
        guard isPowered(c) else {
            return
        }
        for n in 1...4 {
            let difference = c.voltage("\(n)pos", "\(n)neg")
            let previous = c.state["sink\(n)"] ?? 0
            var sinking = previous
            if difference < -Self.hysteresis {
                sinking = 1
            } else if difference > Self.hysteresis {
                sinking = 0
            }
            if sinking != previous {
                c.requireIteration()
            }
            c.state["sink\(n)"] = sinking
            c.resistor("\(n)out", "gnd", sinking == 1 ? 20 : openResistance)
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry(voltageDrop: c.voltage("vcc", "gnd"), isActive: isPowered(c))
        for n in 1...4 {
            let sunk = c.pinCurrent("\(n)out")
            t.current += max(sunk, 0)
            t.isOvercurrent = t.isOvercurrent || sunk > 0.02
        }
        return t
    }
}

/// LM386: the output rests at half the supply and swings by `gain` times the input difference.
struct AudioAmplifierModel: ComponentSimulationModel {
    let modelID = "ic_lm386"

    func stamp(_ c: inout StampContext) {
        c.resistor("inPos", "gnd", 50_000)
        c.resistor("inNeg", "gnd", 50_000)
        guard isPowered(c) else {
            return
        }
        stampAmplifier(&c, output: "out", positive: "inPos", negative: "inNeg",
                       gain: c.double("gain", 20), supplyShare: 0.5, headroom: 1.0, ohms: 1, key: "region")
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out", "gnd")
        let i = -c.pinCurrent("out")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isOvercurrent: abs(i) > 0.5, isActive: isPowered(c))
    }
}

// MARK: - Power

/// DB107: four diodes steering either AC terminal to + and returning through −.
struct BridgeRectifierModel: ComponentSimulationModel {
    let modelID = "bridge_rectifier"
    private static let diodes = [("ac1", "pos"), ("ac2", "pos"), ("neg", "ac1"), ("neg", "ac2")]

    func stamp(_ c: inout StampContext) {
        let junction = Junction(forward: c.double("forwardVoltage", 0.8), onResistance: 0.5)
        for (anode, cathode) in Self.diodes {
            junction.stamp(&c, anode, cathode, key: "vj_\(anode)_\(cathode)")
        }
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("pos", "neg")
        let i = -c.pinCurrent("pos")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isOvercurrent: abs(i) > 1, isActive: i > 1e-4)
    }
}

/// An ideal two-winding transformer behind a secondary winding resistance.
struct TransformerModel: ComponentSimulationModel {
    let modelID = "transformer"

    func stamp(_ c: inout StampContext) {
        let ratio = max(c.double("secondaryTurns", 100), 1e-3) / max(c.double("primaryTurns", 1000), 1e-3)
        let g = 1 / max(c.double("windingResistance", 0.5), 1e-3)
        // Secondary: ratio × Vp behind the winding resistance.
        c.conductance("s1", "s2", g)
        c.transconductance(from: "s2", to: "s1", control: "p1", "p2", g * ratio)
        // Primary draws ratio × the secondary current.
        c.conductance("p1", "p2", g * ratio * ratio)
        c.transconductance(from: "p1", to: "p2", control: "s1", "s2", -g * ratio)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("s1", "s2")
        let i = -c.pinCurrent("s1")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isActive: abs(v) > 0.05)
    }
}

/// An input LED that closes an isolated, bidirectional output.
struct SolidStateRelayModel: ComponentSimulationModel {
    let modelID = "relay_ssr"

    func stamp(_ c: inout StampContext) {
        // The input resistor is folded into the LED's on resistance.
        let resistance = max(c.double("inputResistance", 330), 5)
        Junction(forward: 1.2 + 0.02 * resistance, onResistance: resistance).stamp(&c, "inPos", "inNeg", key: "vj")
        c.resistor("load1", "load2", c.state["on"] == 1 ? 0.1 : openResistance)
    }

    func postSolve(_ c: inout StampContext) -> Bool {
        let on: Double = c.pinCurrent("inPos") >= c.double("onCurrent", 0.005) ? 1 : 0
        let changed = (c.state["on"] ?? 0) != on
        c.state["on"] = on
        return changed
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("load1", "load2")
        let i = c.pinCurrent("load1")
        return ComponentTelemetry(voltageDrop: v, current: i, power: abs(v * i), isOvercurrent: abs(i) > 2, isActive: c.state["on"] == 1)
    }
}

// MARK: - Display & audio

/// Lit segments are reported as `segmentBrightness["<digit 1-4><segment>"]`.
struct QuadSevenSegmentModel: ComponentSimulationModel {
    let modelID = "seven_segment_4digit"
    private static let segments = ["a", "b", "c", "d", "e", "f", "g", "dp"]
    /// How long a multiplexed digit stays visible after its select line moves on.
    private static let persistence = 0.05

    func stamp(_ c: inout StampContext) {
        c.resistor("in", "gnd", 10e6)
        for segment in Self.segments {
            for digit in 1...4 {
                // The segment LED conducts only while its digit cathode is pulled low.
                Junction(forward: 2.0, onResistance: 100).stamp(&c, segment, "d\(digit)", key: "vj_\(segment)\(digit)")
            }
        }
    }

    private func source(_ c: StampContext) -> String {
        let chosen = c.string("source", "Auto")
        guard chosen == "Auto" else {
            return chosen
        }
        if c.isConnected("in") {
            return "Voltage"
        }
        return (1...4).contains { c.isConnected("d\($0)") } ? "Segments" : "Value"
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        var t = ComponentTelemetry(voltageDrop: c.voltage("in", "gnd"))
        switch source(c) {
        case "Segments":
            for digit in 1...4 {
                var lit = 0
                for (bit, segment) in Self.segments.enumerated() {
                    let current = Junction(forward: 2.0, onResistance: 100).evaluate(c.voltage(segment, "d\(digit)")).i
                    if current > 0.001 {
                        lit |= 1 << bit
                        t.current += current
                        t.isOvercurrent = t.isOvercurrent || current > 0.03
                    }
                }
                if lit != 0 {
                    c.state["mask\(digit)"] = Double(lit)
                    c.state["seen\(digit)"] = c.time
                }
                let age = c.time - (c.state["seen\(digit)"] ?? -.infinity)
                if c.isDC ? lit != 0 : age <= Self.persistence {
                    let mask = Int(c.state["mask\(digit)"] ?? 0)
                    for (bit, segment) in Self.segments.enumerated() where mask & (1 << bit) != 0 {
                        t.segmentBrightness["\(digit)\(segment)"] = 1
                    }
                }
            }
        case let mode:
            let value = mode == "Value" ? c.double("value", 0) : t.voltageDrop
            for (index, segments) in SevenSegmentText.digits(for: value).enumerated() {
                for segment in segments {
                    t.segmentBrightness["\(index + 1)\(segment)"] = 1
                }
            }
        }
        t.isActive = !t.segmentBrightness.isEmpty
        t.brightness = t.isActive ? 1 : 0
        return t
    }
}

/// A tone centred on half the supply, scaled by the sound level (1 V peak at full level).
struct ElectretMicrophoneModel: ComponentSimulationModel {
    let modelID = "microphone_electret"

    func stamp(_ c: inout StampContext) {
        c.resistor("vcc", "gnd", 10_000)
        guard isPowered(c) else {
            return
        }
        let level = min(max(c.double("soundLevel", 0.5), 0), 1)
        let tone = c.isDC ? 0 : level * sin(2 * .pi * c.double("frequencyHz", 5) * c.time)
        c.source("out", "gnd", volts: c.voltage("vcc", "gnd") / 2 + tone, ohms: 1_000)
    }

    func telemetry(_ c: inout StampContext) -> ComponentTelemetry {
        let v = c.voltage("out", "gnd")
        return ComponentTelemetry(voltageDrop: v, current: -c.pinCurrent("out"), isActive: isPowered(c) && c.double("soundLevel", 0.5) > 0.02)
    }
}
